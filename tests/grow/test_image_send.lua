local T = require("tam_test")
package.path = "grow/lua/?.lua;" .. package.path
local pack = require("tam_rootstock.pack")
local send = require("tam_rootstock.send")
local S = T.suite("Images over the network")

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

local function ran(command)
    return os.execute("{ " .. command .. "; } >/dev/null 2>&1") == true
end

local function options(extra)
    local found = { target = "root@target", drive = "/dev/sdz", size = "1000", serial = "AB 1",
        hostname = "host", user = "tester" }
    for key, value in pairs(extra or {}) do found[key] = value end
    return found
end

S.test("a system read back must match its image", function()
    T.with_tempdir(function(folder)
        local image, target = folder .. "/image", folder .. "/target"
        file(folder .. "/from/etc/name", "one\n")
        file(folder .. "/from/boot/vmlinuz", "kernel\n")
        assert(os.execute(("mkdir -p '%s' '%s' && cd '%s/from' && tar -cf - --exclude='./boot/*' . | zstd -q -o '%s/root.tar.zst'"
            .. " && tar -cf '%s/boot.tar' boot && tar -C '%s' -xpf '%s/boot.tar'")
            :format(image, target, folder, image, image, target, image)))
        assert(os.execute(("zstd -q -dc '%s/root.tar.zst' | tar -C '%s' -xpf -"):format(image, target)))
        T.ok(ran(pack.compare_root(image, target)))
        T.ok(ran(pack.compare_boot(image, target)))
        file(target .. "/etc/name", "two\n")
        T.ok(not ran(pack.compare_root(image, target)), "a changed file passed")
        file(target .. "/boot/vmlinuz", "kerneL\n")
        T.ok(not ran(pack.compare_boot(image, target)), "a changed boot file passed")
        assert(os.remove(target .. "/boot/vmlinuz"))
        T.ok(not ran(pack.compare_boot(image, target)), "a missing boot file passed")
    end)
end)

S.test("the target, staging folder and drive must be named plainly", function()
    local target, staging = send.check(options())
    T.eq(target, "root@target")
    T.eq(staging, send.staging)
    fails("--target", send.check, options({ target = "-oProxyCommand=x" }))
    fails("--target", send.check, options({ target = "a b" }))
    fails("--staging", send.check, options({ staging = "/var/../etc" }))
    fails("--staging", send.check, options({ staging = "relative" }))
    fails("--serial", send.check, options({ serial = false }))
    fails("--hostname", send.check, options({ hostname = "Bad Name" }))
end)

S.test("the target restores its own copies, and previews without them", function()
    local images = { { rootstock = "arch" }, { rootstock = "void" } }
    local wanted = options({ password_file = "/idol/pw" })
    local preview = send.restore_command(wanted, "/s", images, false)
    T.contains(preview, "--serial 'AB 1'")
    T.contains(preview, "--image '/s/images/arch' --image '/s/images/void' --unchecked")
    T.ok(not preview:find("password", 1, true) and not preview:find("--apply", 1, true))
    local write = send.restore_command(wanted, "/s", images, true)
    T.contains(write, "--password-file '/s/files/password_file' --apply")
    T.ok(not write:find("/idol/pw", 1, true))
end)

-- A stand-in for ssh: the target is a folder here, and restore only records.
local function fake_target(folder)
    file(folder .. "/ssh", ([[#!/bin/sh
[ "$1" = -t ] && shift
case $2 in
    "id -u"*) printf '0\n00000000-0000\ntarget\n' ;;
    *"image restore"*) printf '%%s\n' "$2" >>'%s/restores' ;;
    *) exec sh -c "$2" ;;
esac
]]):format(folder))
    assert(os.execute("chmod +x '" .. folder .. "/ssh'"))
    local image = folder .. "/image"
    file(image .. "/info", "rootstock=arch\nproduct=aaaa\n")
    for _, part in ipairs({ "root.tar.zst", "boot.tar", "BOOTX64.EFI" }) do file(image .. "/" .. part, part) end
    assert(os.execute("cd '" .. image .. "' && sha256sum " .. table.concat(pack.files, " ") .. " >SHA256SUMS"))
    file(folder .. "/bud/grow/start.sh", "true\n")
    local lua = (arg and arg[-1]) or "lua5.5"
    return ("TAM_SSH='%s/ssh' '%s' \"$PWD/grow/drive.lua\" image send --target root@target --staging '%s/staging'"
        .. " --drive /dev/sdz --size 1000 --serial AB --hostname host --user tester --image '%s'")
        :format(folder, lua, folder, image)
end

local function output(command)
    local pipe = assert(io.popen(command .. " 2>&1"))
    local found = pipe:read("a")
    return found, pipe:close() == true
end

S.test("a preview copies no image, and a write copies and then restores", function()
    T.with_tempdir(function(folder)
        local command = fake_target(folder)
        local said, ok = output(command)
        T.ok(ok, said)
        T.contains(said, "answers as target")
        T.ok(not io.open(folder .. "/staging/images/arch/root.tar.zst"), "the preview copied the image")
        -- A copy cut short earlier is replaced, and a whole file is not sent twice.
        file(folder .. "/staging/images/arch/root.tar.zst", "root")
        file(folder .. "/staging/images/arch/boot.tar", "boot.tar")
        said, ok = output(command .. " --apply")
        T.ok(ok, said)
        T.contains(said, "Copy arch root.tar.zst")
        T.ok(not said:find("Copy arch boot.tar", 1, true), "a whole file was sent again")
        T.contains(text(folder .. "/restores"), "--apply")
        T.ok(not io.open(folder .. "/staging/images/arch/info"), "the copy was left behind")
    end)
end)

S.test("a damaged image is refused before the target is touched", function()
    T.with_tempdir(function(folder)
        local command = fake_target(folder)
        file(folder .. "/image/boot.tar", "changed")
        local said, ok = output(command .. " --apply")
        T.ok(not ok, said)
        T.contains(said, "damaged or changed")
        T.ok(not os.execute("test -e '" .. folder .. "/staging'"), "the target was touched")
    end)
end)
return S
