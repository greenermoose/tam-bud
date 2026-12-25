local T = require("tam_test")
package.path = "grow/lua/?.lua;" .. package.path
local image = require("tam_rootstock.image")
local S = T.suite("Four-rootstock drive layout")

local GiB = 1024 ^ 3 // 1
-- The sizes of the comparison stick and of a 500 GB laptop disk.
local stick = 123815854080
local disk = 500107862016

local function file(path, text)
    assert(os.execute("mkdir -p '" .. path:match("^(.*)/") .. "'"))
    local handle = assert(io.open(path, "wb"))
    handle:write(text)
    handle:close()
end

local function read(command)
    local pipe = assert(io.popen(command .. " 2>&1"))
    local text = pipe:read("a")
    return pipe:close() == true, text
end

local function fails(text, ...)
    local ok, reason = pcall(...)
    T.ok(not ok, "expected a refusal: " .. text)
    T.contains(tostring(reason), text)
end

-- A machine with a USB stick (sda) and a SATA disk (sdb), a folder to build
-- in, and stand-ins that record any tool that could change a drive.
local function machine(root)
    local drives = {
        sda = { real = "/sys/devices/pci0/usb1/1-1/host0/block/sda", size = stick, serial = "STICK1" },
        sdb = { real = "/sys/devices/pci0/ata1/host1/block/sdb", size = disk, serial = "DISK1" },
    }
    assert(os.execute("mkdir -p '" .. root .. "/sys/block' '" .. root .. "/work' '" .. root .. "/bin'"))
    for name, item in pairs(drives) do
        local base = root .. item.real
        file(base .. "/size", (item.size // 512) .. "\n")
        file(base .. "/dev", (name == "sda" and "8:0" or "8:16") .. "\n")
        file(base .. "/device/serial", item.serial .. "\n")
        file(base .. "/device/model", "Test drive\n")
        assert(os.execute(("ln -s '%s' '%s/sys/block/%s'"):format(base, root, name)))
    end
    file(root .. "/proc/self/mountinfo", "20 1 8:32 / / rw - ext4 /dev/sdc1 rw\n")
    file(root .. "/proc/swaps", "Filename Type Size Used Priority\n")
    file(root .. "/etc/os-release", "ID=arch\n")
    for _, tool in ipairs({ "sfdisk", "wipefs", "mkfs.fat", "mkfs.btrfs", "mkswap", "btrfs", "cryptsetup", "mount", "umount", "dd" }) do
        file(root .. "/bin/" .. tool, "#!/bin/sh\necho " .. tool .. " >>'" .. root .. "/changed'\n")
    end
    -- df as a 500 GiB disk with the free space in the df-free file.
    file(root .. "/bin/df", "#!/bin/sh\necho 'Filesystem 1024-blocks Used Available Capacity Mounted'\n"
        .. "echo \"x 524288000 1 $(cat '" .. root .. "/df-free') 1% /\"\n")
    file(root .. "/df-free", tostring(100 * GiB // 1024) .. "\n")
    assert(os.execute("chmod +x '" .. root .. "'/bin/*"))
end

local function command(root, arguments)
    return read(("PATH='%s/bin':\"$PATH\" TAM_PROBE_ROOT='%s' sh grow/start.sh image %s"):format(root, root, arguments))
end

local function snapshot(root)
    local _, text = read("cd '" .. root .. "' && find . -printf '%p %y %s %T@\\n' | sort")
    return text
end

local function arguments(root, name, size, serial)
    return ("--drive /dev/%s --size %d --serial %s --work '%s/work'"):format(name, size, serial, root)
end

S.test("both target sizes get a boot partition and one shared Btrfs", function()
    for _, size in ipairs({ stick, disk }) do
        local plan = image.layout({ path = "/dev/sda", size = size }, image.swap)
        T.eq(plan.partitions, 'label: gpt\nsize=4096M, type=U, name="TAM_BOOT"\ntype=L, name="TAM_ROOTS"\n')
        T.eq(table.concat(plan.subvolumes, " "), "@arch @alpine @void @gentoo @swap")
        T.eq(plan.shared, size - 4 * GiB - 2 * 1024 * 1024)
        T.ok(plan.boot_need < image.boot)
    end
    fails("too small for four systems", image.layout, { path = "/dev/sda", size = 31042043904 }, image.swap)
    fails("512 MiB or more", image.layout, { path = "/dev/sda", size = stick }, 100)
end)

S.test("a boot partition too full for the kernels is refused", function()
    local big = {}
    for name, set in pairs(image.kernels) do big[name] = { kernel = set.kernel, initramfs = 400 * 1024 * 1024 } end
    fails("boot partition is too full", image.check_boot, image.boot, big)
    fails("boot partition is too full", image.check_boot, 2 * GiB, image.kernels)
    fails("no kernel size for void", image.boot_need, { arch = big.arch, alpine = big.alpine, gentoo = big.gentoo })
end)

S.test("the mount and a user's quota limit the room to build", function()
    local info = "1 0 8:1 / / rw - ext4 /dev/sda1 rw\n"
        .. "2 1 0:5 / /tmp rw,nosuid - tmpfs tmpfs rw,size=14815084k,usrquota\n"
        .. "3 1 8:2 / /my\\040work rw - ext4 /dev/sda2 rw\n"
    T.eq(image.mount(info, "/tmp/x").kind, "tmpfs")
    T.eq(image.mount(info, "/tmpx").point, "/")
    T.eq(image.mount(info, "/my work/a").point, "/my work")
    local tmp = image.mount(info, "/tmp")
    local room, limit = image.space(tmp, 100 * GiB, 99 * GiB)
    T.eq({ room, limit }, { 79 * GiB, "your quota" })
    fails("building one system needs", image.check_space, "/tmp", image.space(tmp, 12 * GiB, 12 * GiB))
    local capped = { kind = "tmpfs", options = "rw,usrquota,usrquota_block_hardlimit=2g" }
    T.eq(image.space(capped, 100 * GiB, 100 * GiB), 2 * GiB)
    T.eq(image.space({ kind = "ext4", options = "rw" }, 100 * GiB, 50 * GiB), 50 * GiB)
end)

S.test("the preview shows the plan and changes nothing", function()
    T.with_tempdir(function(root)
        machine(root)
        local before = snapshot(root)
        for _, case in ipairs({ { "sda", stick, "STICK1" }, { "sdb", disk, "DISK1" } }) do
            local ok, text = command(root, arguments(root, table.unpack(case)))
            T.ok(ok, text)
            T.contains(text, "@arch @alpine @void @gentoo @swap")
            T.contains(text, "Nothing was changed")
            T.not_contains(text, "encrypted")
        end
        local ok, text = command(root, arguments(root, "sdb", disk, "DISK1") .. " --encrypt")
        T.ok(ok, text)
        T.contains(text, "Partition 1: FAT, 8.0 GiB")
        T.contains(text, "Partition 2: encrypted Btrfs")
        T.eq(snapshot(root), before)
    end)
end)

S.test("every refusal changes nothing", function()
    local good = function(root) return arguments(root, "sda", stick, "STICK1") end
    local cases = {
        { "has serial STICK1, not OTHER", function(root) return arguments(root, "sda", stick, "OTHER") end },
        { "bytes, not", function(root) return arguments(root, "sda", disk, "STICK1") end },
        { "is mounted at /data", good, function(root)
            file(root .. "/proc/self/mountinfo", "30 1 8:0 / /data rw - vfat /dev/sda rw\n")
        end },
        { "building one system needs", good, function(root) file(root .. "/df-free", "1048576\n") end },
        { "--work is missing", function() return "--drive /dev/sda --size " .. stick .. " --serial STICK1" end },
        { "--work is not a folder", function(root) return good(root) .. "/none" end },
        { "writing images is not built yet", function(root) return good(root) .. " --apply" end },
    }
    for _, case in ipairs(cases) do
        T.with_tempdir(function(root)
            machine(root)
            if case[3] then case[3](root) end
            local before = snapshot(root)
            local ok, text = command(root, case[2](root))
            T.ok(not ok, "expected a refusal: " .. case[1])
            T.contains(text, case[1])
            T.eq(snapshot(root), before)
        end)
    end
end)

return S
