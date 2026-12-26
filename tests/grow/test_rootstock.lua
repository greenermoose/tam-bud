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

S.test("a chosen source is the only site for prebuilt packages", function()
    T.with_tempdir(function(root)
        file(root .. "/gentoo.conf", "[gentoo]\npriority = 1\nsync-uri = https://distfiles.gentoo.org/x\n")
        -- The real line, on a folder of the test's own instead of /etc/portage.
        local line = source.portage_only:gsub("/etc/portage/binrepos%.conf", root)
        local words = source.portage_from("file:///usb/packages")
        T.eq(words[5], source.portage_only)
        local pipe = assert(io.popen(("unshare -rm /bin/sh -c '%s' %s sh -c 'cat %s/*; echo args: $1' x one 2>&1")
            :format(line, words[6], root)))
        T.eq(pipe:read("a"), "[chosen]\nsync-uri = file:///usb/packages\nverify-signature = true\nargs: one\n")
        pipe:close()
        T.contains(assert(io.open(root .. "/gentoo.conf")):read("a"), "distfiles.gentoo.org")
        T.eq(io.open(root .. "/chosen.conf"), nil)
    end)
    T.contains(assert(io.open("grow/start.sh")):read("a"), "unshare -m /bin/sh -c '" .. source.portage_only .. "' ")
end)

S.test("a chosen mirror is put over the system's own for one command", function()
    local arch, alpine, void = require("tam_rootstock.arch"), require("tam_rootstock.alpine"), require("tam_rootstock.void")
    local function any() return true end
    T.with_tempdir(function(root)
        file(root .. "/list", "the system's own\n")
        local words = source.site_from({ server_files = { root .. "/none", root .. "/list" }, server = alpine.server },
            "http://m/alpine")
        for index, word in ipairs(words) do words[index] = drive.quote(word) end
        words[2] = "-rm"
        local pipe = assert(io.popen(table.concat(words, " ") .. " sh -c 'cat " .. root .. "/list; echo args: $1' x 'one two' 2>&1"))
        T.eq(pipe:read("a"), alpine.server("http://m/alpine") .. "args: one two\n")
        pipe:close()
        T.eq(source.read(root .. "/list"), "the system's own\n")
        fails("there is no " .. root .. "/none", source.site_from,
            { server_files = { root .. "/none" }, server = alpine.server }, "http://m")
    end)
    local words = source.site_from(arch, "http://m/arch", any)
    T.eq({ words[6], words[7] }, { "/etc/pacman.d/mirrorlist", "Server = http://m/arch/$repo/os/$arch\n" })
    T.eq(source.site_from(alpine, "http://m/alpine", any)[6], "/etc/apk/repositories")
    -- A new Void has only the packaged file; one in /etc is read instead of it.
    words = source.site_from(void, "http://m/void", function(path) return path:match("^/usr") ~= nil end)
    T.eq(words[6], "/usr/share/xbps.d/00-repository-main.conf")
    T.eq(void.mirror("http://m/void", true), void.server("http://m/void"))
    T.eq(void.mirror("http://m/void/", false),
        "repository=http://m/void/current\nrepository=http://m/void/current/nonfree\n")
    fails("does not check package signatures in a folder", void.mirror, "file:///usb/distro/void", true)
end)

S.test("Grow names and uses the chosen mirror, and refreshes Void's package list", function()
    local grow, alpine, void = require("tam_rootstock.grow"), require("tam_rootstock.alpine"), require("tam_rootstock.void")
    local function options(stock, name, address)
        return { stock = stock, user = "fred", repositories = "GIT", ref = "abc",
            source = source.new("network", address, name, stock.official) }
    end
    local own = options(alpine, "alpine")
    T.eq(grow.site(own), nil)
    T.contains(grow.describe(own, alpine), "Packages come from the sites this system is set to use.")
    T.eq(grow.site(options(gentoo, "gentoo", "http://m")), nil)
    local real = source.site_from
    source.site_from = function(stock, base) return real(stock, base, function() return true end) end
    local ok, reason = pcall(function()
        local chosen = options(alpine, "alpine", "http://m/")
        T.contains(grow.describe(chosen, alpine), "Packages come from http://m/distro/alpine.")
        T.contains(grow.site(chosen), "'http://m/distro/alpine/v3.25/main\n")
        local usb = options(void, "void", "/run/tam-source")
        usb.source = source.new("usb", "/run/tam-source", "void", void.official)
        fails("Serve it over HTTP", grow.describe, usb, void)
    end)
    source.site_from = real
    assert(ok, reason)
    T.eq(tools.plan("void", { "git" }), "xbps-install -Sy git")
    local ran = {}
    T.with_tempdir(function(root)
        file(root .. "/packaging/void/ibus.lua", "")
        file(root .. "/packaging/void/chromium-pwrite.lua", "")
        void.grow_packages({ cultivar = root, run = function(command) ran[#ran + 1] = command end })
    end)
    T.contains(ran[1], "xbps-install -Sy lua55 ")
end)

S.test("an unsigned stage3 list is passed over, never used", function()
    local asked, signed = {}, {}
    local get = { base = "SITE", exists = function() return true end,
        get = function(path, to) asked[#asked + 1] = path:match("[^/]+$"); return to end }
    local function run() assert(signed[asked[#asked]], "failed: gpg") end
    signed["latest-stage3.txt"] = true
    T.eq(gentoo.signed_list(get, "/w", run), "/w/stage3.txt")
    T.eq(asked, { "latest-stage3-amd64-openrc.txt", "latest-stage3.txt" })
    signed = {}
    fails("no valid signature at SITE", gentoo.signed_list, get, "/w", run)
    -- A USB folder may hold only the first list.
    asked, get.exists = {}, function() return false end
    fails("no valid signature", gentoo.signed_list, get, "/w", run)
    T.eq(#asked, 1)
end)

S.test("checking signatures leaves no agent running on the new drive", function()
    local gpg = {}
    -- The run ends at the list, which does not exist here.
    pcall(gentoo.place, { target = "/nowhere", step = function() end,
        run = function(c) if c:find("gpg ", 1, true) then gpg[#gpg + 1] = c end end,
        source = { get = function(_, to) return to end } })
    T.eq(#gpg, 2)
    for _, command in ipairs(gpg) do T.contains(command, "--no-autostart") end
end)

local function kernel(root, version, without)
    file(root .. "/boot/vmlinuz-" .. version, without == "image" and "" or ("\0"):rep(0x202) .. "HdrS\1\2")
    if without ~= "initramfs" then file(root .. "/boot/initramfs-" .. version .. ".img", "x") end
    if without ~= "modules" then file(root .. "/modules/" .. version .. "/modules.dep", "") end
end

-- installkernel runs the menu script with the version and path it installed.
local function menu(root, version)
    local pipe = assert(io.popen(("TAM_BOOT='%s/boot' TAM_MODULES='%s/modules' sh grow/limine-menu.sh %s 2>&1")
        :format(root, root, version and version .. " /boot/vmlinuz-" .. version or "")))
    local text = pipe:read("a")
    local ok = pipe:close() == true
    local conf = io.open(root .. "/boot/limine.conf", "rb")
    local after = conf and conf:read("a")
    if conf then conf:close() end
    T.eq(io.open(root .. "/boot/limine.conf.new"), nil)
    return ok, text, after
end

local function titles(conf)
    local found = {}
    for title in ("\n" .. conf):gmatch("\n/([^\n]+)") do found[#found + 1] = title end
    return found
end

S.test("the Limine menu lists kernels newest first", function()
    T.with_tempdir(function(root)
        file(root .. "/boot/limine.conf", prepare.limine_config("Gentoo Linux", "abcd", "forcedeth.msi=0"))
        kernel(root, "6.18.9-gentoo-dist-bin")
        local ok, text, conf = menu(root)
        T.ok(ok, text)
        T.eq(titles(conf), { "Gentoo Linux", "Gentoo Linux (basic graphics)" })
        T.contains(conf, "timeout: 3\n")
        T.contains(conf, "    path: boot():/vmlinuz-6.18.9-gentoo-dist-bin\n")
        T.contains(conf, "    module_path: boot():/initramfs-6.18.9-gentoo-dist-bin.img\n")
        T.contains(conf, "    cmdline: root=UUID=abcd ro forcedeth.msi=0\n")
        T.contains(conf, "    cmdline: root=UUID=abcd ro forcedeth.msi=0 nomodeset\n")
        -- As text, 6.18.9 sorts after 6.18.68.
        kernel(root, "6.18.68-gentoo-dist-bin")
        ok, text, conf = menu(root, "6.18.68-gentoo-dist-bin")
        T.ok(ok, text)
        T.eq(titles(conf), { "Gentoo Linux", "Gentoo Linux (basic graphics)",
            "Gentoo Linux, Linux 6.18.9-gentoo-dist-bin" })
        T.ok(conf:find("vmlinuz-6.18.68", 1, true) < conf:find("vmlinuz-6.18.9", 1, true))
        local _, _, again = menu(root)
        T.eq(again, conf)
        -- Removing a kernel's package takes its modules, not its files in /boot.
        assert(os.execute("rm -r '" .. root .. "/modules/6.18.9-gentoo-dist-bin'"))
        ok, text, conf = menu(root)
        T.ok(ok, text)
        T.not_contains(conf, "6.18.9-")
    end)
end)

S.test("the Limine menu keeps what the user changed", function()
    T.with_tempdir(function(root)
        local text = prepare.limine_config("Gentoo Linux", "abcd", nil)
        text = text:gsub("timeout: 3", "timeout: 10"):gsub("/Gentoo Linux\n", "/My computer\n")
            :gsub("abcd ro", [==[abcd ro quiet a="b\\c&d"]==])
        file(root .. "/boot/limine.conf", text .. "\n/Other system\n    protocol: efi\n    path: boot():/other.efi\n")
        kernel(root, "6.18.68")
        local ok, said, conf = menu(root)
        T.ok(ok, said)
        T.eq(titles(conf), { "My computer", "My computer (basic graphics)", "Other system" })
        T.contains(conf, "timeout: 10\n")
        T.contains(conf, [==[    cmdline: root=UUID=abcd ro quiet a="b\\c&d"]==] .. "\n")
        T.contains(conf, "/Other system\n    protocol: efi\n    path: boot():/other.efi\n")
    end)
end)

S.test("a kernel that cannot start never replaces the Limine menu", function()
    for _, without in ipairs({ "image", "initramfs", "modules" }) do
        T.with_tempdir(function(root)
            local before = prepare.limine_config("Gentoo Linux", "abcd", nil)
            file(root .. "/boot/limine.conf", before)
            kernel(root, "6.18.70", without)
            local ok, text, conf = menu(root)
            T.ok(not ok, without)
            T.contains(text, "Nothing was changed")
            T.eq(conf, before)
            kernel(root, "6.18.68")
            ok, text, conf = menu(root, "6.18.70")
            T.ok(not ok, without)
            T.contains(text, "Linux 6.18.70 is not in the menu")
            T.contains(conf, "vmlinuz-6.18.68\n")
            T.not_contains(conf, "6.18.70")
        end)
    end
    T.with_tempdir(function(root)
        kernel(root, "6.18.68")
        local ok, text = menu(root)
        T.ok(not ok)
        T.contains(text, "Is the boot partition mounted?")
        file(root .. "/boot/limine.conf", "timeout: 3\n\n/Mine\n    cmdline: root=/dev/sda3\n")
        ok, text = menu(root)
        T.ok(not ok)
        T.contains(text, "marks. Nothing was changed")
    end)
end)

S.test("Portage gets a USB folder as a plain path to distfiles", function()
    T.eq(source.portage_mirror("file:///run/tam-source/distro/gentoo/"), "/run/tam-source/distro/gentoo/distfiles")
    T.eq(source.portage_mirror("http://10.0.2.2:1/distro/gentoo"), "http://10.0.2.2:1/distro/gentoo")
    local ran = {}
    T.with_tempdir(function(root)
        file(root .. "/packaging/gentoo/profiles/repo_name", "tamlinux\n")
        gentoo.grow_packages({ cultivar = root, write = function() end,
            source = source.new("usb", "/run/tam-source", "gentoo", gentoo.official),
            run = function(command) ran[#ran + 1] = command end })
    end)
    local text = table.concat(ran, "\n")
    T.contains(text, "'file:///run/tam-source/distro/gentoo/releases/amd64/binpackages/23.0/x86-64' emerge ")
    T.contains(text, "GENTOO_MIRRORS='/run/tam-source/distro/gentoo/distfiles https://distfiles.gentoo.org'")
end)

S.test("names are checked", function()
    prepare.check_names({ hostname = "macpeggy", user = "fred" })
    T.eq(prepare.here_zone("/usr/share/zoneinfo/America/New_York\n", ""), "America/New_York")
    T.eq(prepare.here_zone("", "Europe/Paris\n"), "Europe/Paris")
    T.eq(prepare.here_zone("", ""), nil)
    T.eq(prepare.check_zone("Etc/GMT+5"), "Etc/GMT+5")
    fails("--timezone", prepare.check_zone, "../etc/passwd")
    fails("--timezone", prepare.check_zone, "a;reboot")
    T.with_tempdir(function(root)
        assert(os.execute(("mkdir -p '%s/usr/share/zoneinfo/America' '%s/etc'"):format(root, root)))
        assert(io.open(root .. "/usr/share/zoneinfo/America/New_York", "wb")):close()
        local ran, said = {}, {}
        local function run(command) ran[#ran + 1] = command; assert(os.execute(command)) end
        local function log(line) said[#said + 1] = line end
        prepare.set_zone(root, "Europe/Paris", run, log)
        T.eq(#ran, 0)
        T.contains(said[1], "starts on UTC")
        prepare.set_zone(root, "America/New_York", run, log)
        T.contains(ran[1], "ln -sfn /usr/share/zoneinfo/America/New_York")
    end)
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
    T.contains(table.concat(ran, "\n"), "test ! -e /etc/init.d/chronyd || rc-update add chronyd default")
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

S.test("the Git base is GitHub unless a plain address is given", function()
    local grow = require("tam_rootstock.grow")
    T.eq(grow.git_base(nil), "https://github.com/greenermoose")
    T.eq(grow.git_base("git://bosgame:9418/"), "git://bosgame:9418")
    T.eq(grow.git_base("http://192.168.1.5:8079/git"), "http://192.168.1.5:8079/git")
    T.eq(grow.git_base("file:///mnt/tam-git"), "file:///mnt/tam-git")
    for _, bad in ipairs({ "", "bosgame", "ssh://host/x", "ext::sh -c id", "https://", "https://-x/y",
        "https://a@host/y", "https://host/a b", "https://host/$(id)", "https://host/';id", "https://host/a/../b",
        "https://host/?x", "file://host/x", "file:///x\nid" }) do
        fails("--git-base", grow.git_base, bad)
    end
end)

local function sh(command)
    local pipe = assert(io.popen("export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=T GIT_COMMITTER_NAME=T"
        .. " GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_EMAIL=t@example.invalid; " .. command))
    local text = pipe:read("a")
    T.ok(pipe:close(), "failed: " .. command)
    return (text:gsub("%s+$", ""))
end

S.test("grow's clones move to the Git base and to the pinned libtam", function()
    local grow = require("tam_rootstock.grow")
    T.with_tempdir(function(root)
        local work, server, parent = root .. "/work", root .. "/server", root .. "/opt"
        sh(("mkdir -p %s/lua %s %s && git init -q -b main %s && echo one >%s/lua/a && git -C %s add . &&"
            .. " git -C %s commit -qm one"):format(work, server, parent, work, work, work, work))
        local function head(dir) return sh("git -C " .. dir .. " rev-parse HEAD") end
        local first = head(work)
        local function run(command) sh(command) end
        sh(("git clone -q --bare %s %s/libtam.git"):format(work, server))
        grow.libtam("file://" .. server, parent, first, run)
        T.eq(head(parent .. "/libtam"), first)
        -- Already pinned: nothing is fetched.
        grow.libtam("file://" .. root .. "/absent", parent, first, function() error("fetched") end)

        sh(("echo two >%s/lua/a && git -C %s commit -qam two && git -C %s push -q %s/libtam.git main")
            :format(work, work, work, server))
        local second = head(work)
        sh(("git -C %s/libtam remote set-url origin file://%s/old"):format(parent, root))
        grow.libtam("file://" .. server, parent, second, run)
        T.eq(head(parent .. "/libtam"), second)
        T.eq(sh(("git -C %s/libtam remote get-url origin"):format(parent)), "file://" .. server .. "/libtam.git")

        fails("failed", grow.clone, "file://" .. server, "libtam", parent, ("0"):rep(40), run)
        fails("failed", grow.clone, "file://" .. root .. "/absent", "libtam", parent, first, run)

        -- A clone cut short never got its name, and is made again.
        sh(("mkdir -p %s/new/.libtam.partial/.git"):format(root))
        grow.clone("file://" .. server, "libtam", root .. "/new", first, run)
        T.eq(head(root .. "/new/libtam"), first)
        T.eq(sh("ls -A " .. root .. "/new"), "libtam")
        file(root .. "/new/libtam/lua/a", "")
        fails("failed", grow.clone, "file://" .. server, "libtam", root .. "/new", first, run)
        T.contains(sh(("cd %s/new/libtam && git status --porcelain"):format(root)), "M lua/a")

        local edited = assert(io.open(parent .. "/libtam/lua/a", "a"))
        edited:write("mine\n")
        edited:close()
        fails("has changes", grow.libtam, "file://" .. server, parent, first, run)
        sh(("git -C %s/libtam checkout -qf main"):format(parent))
        fails("is on a branch", grow.libtam, "file://" .. server, parent, second, run)
        sh(("rm -rf %s/libtam/.git"):format(parent))
        fails("not a Git clone", grow.libtam, "file://" .. server, parent, second, run)
    end)
end)

return S
