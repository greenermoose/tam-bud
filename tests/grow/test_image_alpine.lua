local T = require("tam_test")
package.path = "grow/lua/?.lua;" .. package.path
local alpine = require("tam_rootstock.alpine")
local S = T.suite("Alpine images")

local function file(path, text)
    assert(os.execute("mkdir -p '" .. path:match("^(.*)/") .. "'"))
    local handle = assert(io.open(path, "wb"))
    handle:write(text)
    handle:close()
end

local function read(path)
    local handle = io.open(path, "rb")
    if not handle then return nil end
    local found = handle:read("a")
    handle:close()
    return found
end

local function index(extra)
    local depends = {}
    for number = 1, 60 do depends[#depends + 1] = ("linux-firmware-kept%02d=1-r0"):format(number) end
    for _, name in ipairs({ "qcom", "mellanox", "mrvl", "libertas", "mwl8k", "mwlwifi", "qed", "qlogic",
        "netronome", "liquidio", "amd-ucode" }) do
        if name ~= extra then depends[#depends + 1] = "linux-firmware-" .. name .. "=1-r0" end
    end
    return "P:other\nD:linux-firmware-nope=1\n\nP:linux-firmware\nV:1-r0\nD:" .. table.concat(depends, " ") .. "\n\n"
end

S.test("the firmware list leaves out what Arch leaves out", function()
    local names = alpine.firmware(index())
    T.eq(#names, 60)
    T.eq(names[1], "linux-firmware-kept01")
end)

S.test("a renamed firmware package is noticed", function()
    local ok, reason = pcall(alpine.firmware, index("qcom"))
    T.ok(not ok)
    T.contains(tostring(reason), "linux-firmware-qcom")
end)

local function hook(root, argument)
    file(root .. "/hook", alpine.hook)
    return os.execute(("TAM_BOOT='%s/boot' TAM_RELEASE_FILE='%s/release' TAM_SETTINGS='%s/settings'"
        .. " TAM_MENU='%s/menu' sh '%s/hook' %s >/dev/null 2>&1"):format(root, root, root, root, root, argument))
end

S.test("the apk hook names the kernel by release and drops the old copy", function()
    T.with_tempdir(function(root)
        file(root .. "/release", "6.18.9-0-lts\n")
        file(root .. "/boot/vmlinuz-lts", "kernel")
        file(root .. "/boot/initramfs-lts", "initramfs")
        file(root .. "/boot/vmlinuz-6.18.8-0-lts", "old")
        file(root .. "/boot/initramfs-6.18.8-0-lts.img", "old")
        file(root .. "/settings", "name=alpine\n")
        file(root .. "/menu", "#!/bin/sh\necho \"$1\" >\"$(dirname \"$0\")/called\"\n")
        assert(os.execute("chmod 755 '" .. root .. "/menu'"))
        file(root .. "/boot/amd-ucode.img", "amd ")
        assert(os.execute("ln -s . '" .. root .. "/boot/boot'"))
        T.ok(hook(root, "post-commit"))
        T.ok(not os.execute("test -L '" .. root .. "/boot/boot'"))
        T.eq(read(root .. "/boot/vmlinuz-6.18.9-0-lts"), "kernel")
        T.eq(read(root .. "/boot/initramfs-6.18.9-0-lts.img"), "amd initramfs")
        T.eq(read(root .. "/boot/vmlinuz-6.18.8-0-lts"), nil)
        T.eq(read(root .. "/boot/initramfs-6.18.8-0-lts.img"), nil)
        T.eq(read(root .. "/called"), "6.18.9-0-lts\n")
        T.eq(read(root .. "/boot/initramfs-lts"), nil)
        -- A change that rebuilds nothing leaves the moved file in place.
        T.ok(hook(root, "post-commit"))
        T.eq(read(root .. "/boot/initramfs-6.18.9-0-lts.img"), "amd initramfs")
    end)
end)

S.test("the apk hook does nothing before a change and fails without a kernel", function()
    T.with_tempdir(function(root)
        file(root .. "/release", "6.18.9-0-lts\n")
        T.ok(hook(root, "pre-commit"))
        T.ok(not hook(root, "post-commit"))
    end)
end)

S.test("the image starts from its Btrfs subvolume and leaves out GTK's makers", function()
    T.contains(alpine.cmdline, "btrfs")
    T.contains(alpine.mkinitfs, " btrfs ")
    local base = " " .. table.concat(alpine.base, " ") .. " "
    T.ok(not base:find(" linux-firmware ", 1, true))
    T.ok(not base:find(" oo7 ", 1, true))
    T.contains(base, " procps-ng ")
    -- The clock: zones to choose from, and the time from the network.
    T.contains(base, " tzdata ")
    T.contains(table.concat(alpine.services.default, " "), "ntpd")
end)

S.test("a finished image asks Alpine's own site for updates", function()
    T.eq(alpine.server_file, "/etc/apk/repositories")
    T.eq(alpine.server(alpine.official),
        "https://dl-cdn.alpinelinux.org/alpine/v3.25/main\nhttps://dl-cdn.alpinelinux.org/alpine/v3.25/community\n")
end)
return S
