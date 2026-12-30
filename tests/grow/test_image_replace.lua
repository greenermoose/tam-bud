local T = require("tam_test")
package.path = "grow/lua/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") or "")
    .. "/.local/share/tamlinux/lua/?.lua;/usr/share/tamlinux/lua/?.lua;" .. package.path
local replace = require("tam_rootstock.replace")
local S = T.suite("Replacing one system")

local function file(path, text)
    assert(os.execute("mkdir -p '" .. path:match("^(.*)/") .. "'"))
    local handle = assert(io.open(path, "wb"))
    handle:write(text)
    handle:close()
end

local function text(path)
    local handle = io.open(path, "rb")
    if not handle then return nil end
    local found = handle:read("a")
    handle:close()
    return found
end

local function fails(wanted, ...)
    local ok, reason = pcall(...)
    T.ok(not ok, "expected a refusal: " .. wanted)
    T.contains(tostring(reason), wanted)
end

local function part(name, body)
    return "# tam-bud kernels " .. name .. ": start\n" .. body .. "# tam-bud kernels " .. name .. ": end\n"
end

S.test("only one system's part of the menu is taken and put back", function()
    local conf = "timeout: 3\n\n" .. part("arch", "/Arch\n") .. "\n" .. part("void", "/Void\n") .. "tail\n"
    T.eq(replace.section(conf, "arch"), part("arch", "/Arch\n"))
    T.eq(replace.section(conf, "void"), part("void", "/Void\n"))
    local changed = replace.put_section(conf, "void", part("void", "/Void %1\n"))
    T.eq(changed, "timeout: 3\n\n" .. part("arch", "/Arch\n") .. "\n" .. part("void", "/Void %1\n") .. "tail\n")
    T.eq(replace.put_section(changed, "void", replace.section(conf, "void")), conf)
    fails("no part for gentoo", replace.section, conf, "gentoo")
end)

S.test("the running system must be one of the drive's own", function()
    T.with_tempdir(function(root)
        fails("does not share a drive", replace.running, root)
        file(root .. "/etc/tam-bud-boot", "name=void\nconf=/efi/limine.conf\n")
        file(root .. "/proc/self/mountinfo", "1 1 0:1 / / rw - rootfs rootfs rw\n"
            .. "22 1 0:20 /@void / rw,noatime shared:1 - btrfs /dev/dm-0 rw,subvol=/@void\n")
        T.eq(replace.running(root), { name = "void", device = "/dev/dm-0" })
        file(root .. "/proc/self/mountinfo", "22 1 0:20 /@void-old / rw - btrfs /dev/dm-0 rw\n")
        fails("was not started as @void", replace.running, root)
    end)
end)

local passwd = "root:x:0:0::/root:/bin/bash\nsshd:x:101:101::/:/bin/false\n"
    .. "ada:x:1000:1000:Ada L's:/home/ada:/bin/bash\nbo:x:1001:1000::/home/bo:/usr/bin/fish\nnobody:x:65534:65534::/:/bin/false\n"
local group = "root:x:0:\nwheel:x:10:ada\ndocker:x:990:ada\nvideo:x:27:bo\nada:x:1000:\nclub:x:1005:bo,ada\nnogroup:x:65534:\n"
local shadow = "root:$y$rr:20000::::::\nsshd:!:1::::::\nada:$y$aa:20001:0:99999:7:::\nbo:!:1::::::\n"

S.test("people and their groups are read, and system accounts are not", function()
    local people = replace.people(passwd, group, shadow)
    T.eq(#people.users, 2)
    T.eq(people.users[1].comment, "Ada L's")
    T.eq(people.users[1].groups, { "wheel", "docker", "club" })
    T.eq(people.groups, { { name = "ada", gid = "1000" }, { name = "club", gid = "1005" } })
    T.eq(people.shadow.sshd, nil)
    fails("no password entry for root", replace.people, passwd, group, "ada:x:1\n")
end)

S.test("the same people are made again with their numbers and groups", function()
    local people = replace.people(passwd, group, shadow)
    local commands, missing = replace.account_commands(people, "root:x:0:\nwheel:x:10:\nvideo:x:27:\nplugdev:x:46:\n",
        "plugdev,video", "wheel", function(shell) return shell == "/bin/bash" end)
    T.eq(commands, {
        "groupadd -g 1000 'ada'",
        "groupadd -g 1005 'club'",
        "useradd -M -u 1000 -g 1000 -d '/home/ada' -s '/bin/bash' -c 'Ada L'\\''s' 'ada'",
        "usermod -aG 'wheel,club,plugdev,video' 'ada'",
        "useradd -M -u 1001 -g 1000 -d '/home/bo' -s '/bin/bash' -c '' 'bo'",
        "usermod -aG 'video,club' 'bo'",
    })
    T.eq(missing, { "ada in docker" })
    T.not_contains(table.concat(commands, "\n"), "$y$")
end)

S.test("passwords move and system accounts keep the new system's lines", function()
    local people = replace.people(passwd, group, shadow)
    local new = "root:!:1::::::\nsshd:new:1::::::\nada:!:2:0:99999:7:::\nbo:!:2::::::\n"
    T.eq(replace.shadow(new, people.shadow), "root:$y$rr:20000::::::\nsshd:new:1::::::\n"
        .. "ada:$y$aa:20001:0:99999:7:::\nbo:!:1::::::\n")
    fails("no account for", replace.shadow, "root:!:1::::::\n", people.shadow)
end)

S.test("a drive or boot partition without room is refused", function()
    local info = { folder = "/i", installed_kib = "3000000", boot_kib = "250000" }
    replace.check_room(info, 5 * 2 ^ 30, 400 * 2 ^ 20)
    fails("the drive has 3.0 GiB free", replace.check_room, info, 3 * 2 ^ 30, 400 * 2 ^ 20)
    fails("the boot partition has 100 MiB free", replace.check_room, info, 5 * 2 ^ 30, 100 * 2 ^ 20 // 1)
end)

-- Plain folders stand in for the subvolumes and the boot partition. Arguments:
-- folder, renames done before the power went, and commands undo may run before
-- it goes again (0: all of them).
local driver = [=[
package.path = "grow/lua/?.lua;" .. package.path
local root, done, limit = arg[1], tonumber(arg[2]), tonumber(arg[3])
local prepare = require("tam_rootstock.prepare")
local replace = require("tam_rootstock.replace")
replace.top, replace.efi = root .. "/top", root .. "/efi"
prepare.mount = function() end
local count = 0
prepare.runner = function()
    return function(command)
        count = count + 1
        if limit > 0 and count > limit then error("POWER CUT", 0) end
        assert(os.execute(command), command)
    end
end
for index, command in ipairs(replace.switch_commands(replace.top, replace.efi, "void")) do
    if index <= done then assert(os.execute(command), command) end
end
if limit >= 0 then
    if done >= 2 then
        local home = assert(io.open(root .. "/top/@void/home/later", "w"))
        home:write("later"); home:close()
    end
    local ok, reason = pcall(replace.undo, "void", { name = "arch", device = "/dev/x" }, function() end)
    if not ok and reason ~= "POWER CUT" then error(reason, 0) end
    print(ok and "undone" or "cut")
else
    replace.drop({ name = "void", device = "/dev/x" }, function() end)
end
]=]

local menu_old = "timeout: 3\n" .. part("arch", "/Arch\n") .. part("void", "/Void old\n")
local menu_new = "timeout: 3\n" .. part("arch", "/Arch\n") .. part("void", "/Void new\n")

local function drive_folder(root)
    for name, body in pairs({
        btrfs = 'for p; do :; done; rm -rf "$p"', umount = "exit 0", sync = "exit 0",
        cp = 'case $2 in --reflink=always) shift 2; set -- -a "$@";; esac; exec /bin/cp "$@"',
    }) do
        file(root .. "/bin/" .. name, "#!/bin/sh\n" .. body .. "\n")
    end
    assert(os.execute("chmod 755 '" .. root .. "'/bin/*"))
    file(root .. "/driver.lua", driver)
    for _, item in ipairs({ { "", "old" }, { "-new", "new" } }) do
        file(root .. "/top/@void" .. item[1] .. "/etc/which", item[2])
        file(root .. "/top/@void" .. item[1] .. "/home/first", "first")
        file(root .. "/top/@void" .. item[1] .. "/root/.local/lib/lua/5.5/ffi.so", item[2])
        file(root .. "/top/@void" .. item[1] .. "/root/note", item[2])
        file(root .. "/efi/void" .. item[1] .. "/vmlinuz", item[2])
    end
    file(root .. "/efi/limine.conf", menu_old)
    file(root .. "/efi/limine.conf.tam-new", menu_new)
    file(root .. "/efi/void/tam-menu", part("void", "/Void old\n"))
end

local function drive_run(root, done, limit)
    -- with_top removes the mount point; here it holds the subvolumes, so rmdir fails and that is fine.
    local lua = (arg and arg[-1]) or "lua5.5"
    local pipe = assert(io.popen(("PATH='%s/bin':$PATH '%s' '%s/driver.lua' '%s' %d %d 2>&1"):format(root, lua, root, root, done, limit)))
    local said = pipe:read("a")
    T.ok(pipe:close(), said)
    return said
end

local function check_old(root, done, where)
    T.eq(text(root .. "/top/@void/etc/which"), "old", where)
    T.eq(text(root .. "/top/@void/home/first"), "first", where)
    T.eq(text(root .. "/top/@void/home/later"), done >= 2 and "later" or nil, where)
    T.eq(text(root .. "/top/@void/root/note"), done >= 2 and "new" or "old", where)
    T.eq(text(root .. "/top/@void/root/.local/lib/lua/5.5/ffi.so"), "old", where)
    T.eq(text(root .. "/efi/void/vmlinuz"), "old", where)
    T.eq(text(root .. "/efi/limine.conf"), menu_old, where)
    local pipe = assert(io.popen(("cd '%s' && ls -d top/* efi/* efi/void/*"):format(root)))
    T.eq(pipe:read("a"), "efi/limine.conf\nefi/void\nefi/void/vmlinuz\ntop/@void\n", where)
    pipe:close()
end

S.test("undo works after a power cut at any point of the change", function()
    for done = 0, 5 do
        T.with_tempdir(function(root)
            drive_folder(root)
            T.contains(drive_run(root, done, 0), "undone")
            check_old(root, done, "cut after rename " .. done)
        end)
    end
end)

S.test("an undo that is cut off finishes when it is run again", function()
    for limit = 1, 20 do
        local cut
        T.with_tempdir(function(root)
            drive_folder(root)
            cut = drive_run(root, 5, limit):find("cut", 1, true)
            if cut then
                -- done = 0 changes nothing first; what was written later must still be there.
                local said = drive_run(root, 0, 0)
                T.contains(said, "undone")
            end
            check_old(root, 5, "undo cut after command " .. limit)
        end)
        if not cut then T.ok(limit > 5, "too few commands were tried"); return end
    end
    error("undo never finished")
end)

S.test("a folder is carried whole, but the system keeps its own libraries", function()
    T.with_tempdir(function(root)
        drive_folder(root)
        local from, to = root .. "/top/@void", root .. "/top/@void-new"
        local command = ("PATH='%s/bin':$PATH sh -c \"$(cat '%s/command')\""):format(root, root)
        file(root .. "/command", replace.folder_command(from, to, "/root"))
        file(from .. "/root/.local/share/mine", "mine")
        file(to .. "/root/image-only", "x")
        -- Cut off just before the folder took its place, then run again.
        assert(os.execute(("mkdir '%s/root.tam' && mv '%s/root' '%s/root.was'"):format(to, to, to)))
        for _ = 1, 2 do
            T.ok(os.execute(command))
            T.eq(text(to .. "/root/note"), "old")
            T.eq(text(to .. "/root/.local/share/mine"), "mine")
            T.eq(text(to .. "/root/.local/lib/lua/5.5/ffi.so"), "new")
            T.eq(text(to .. "/root/image-only"), nil)
            T.ok(not os.execute(("test -e '%s/root.tam' -o -e '%s/root.was'"):format(to, to)))
        end
    end)
end)

S.test("the finished change starts the new system, and dropping removes only the old", function()
    T.with_tempdir(function(root)
        drive_folder(root)
        drive_run(root, 5, -1)
        T.eq(text(root .. "/top/@void/etc/which"), "new")
        T.eq(text(root .. "/efi/void/vmlinuz"), "new")
        T.eq(text(root .. "/efi/limine.conf"), menu_new)
        T.eq(text(root .. "/top/@void-old/etc/which"), nil)
        T.eq(text(root .. "/efi/void-old/vmlinuz"), nil)
    end)
end)

S.test("the commands say what is missing", function()
    local function said(words)
        local lua = (arg and arg[-1]) or "lua5.5"
        local pipe = assert(io.popen("TAM_STOCK=arch " .. lua .. " grow/drive.lua image " .. words .. " 2>&1"))
        local found = pipe:read("a")
        T.ok(not pipe:close(), found)
        return found
    end
    T.contains(said("replace"), "--image is missing")
    T.contains(said("undo"), "--rootstock is missing")
    T.contains(said("undo --rootstock windows"), "no such system")
    T.contains(said("replace --encrypt --image /none"), "image restore and image send only")
end)

return S
