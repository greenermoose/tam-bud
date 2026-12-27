local T = require("tam_test")
package.path = "grow/lua/?.lua;" .. package.path
local check = require("tam_rootstock.boot_check")
local pack = require("tam_rootstock.pack")
local image = require("tam_rootstock.image")
local S = T.suite("Shared boot partition")
local systems = {}
for _, id in ipairs(image.rootstocks) do
    systems[#systems + 1] = { rootstock = id, stock = require("tam_rootstock." .. id) }
end

local function menu(lock)
    local text = pack.menu_config(systems, "abc", nil, lock)
    return (text:gsub("/([^\n]+)\n    cmdline: ([^\n]+)\n", function(title, args)
        local id = args:match("@(%l+)")
        local files = ("    protocol: linux\n    path: boot():/%s/vmlinuz-1\n" ..
            "    module_path: boot():/%s/initramfs-1.img\n    cmdline: %s"):format(id, id, args)
        return "/" .. title .. "\n" .. files .. "\n/" .. title .. " (basic graphics)\n" .. files .. " nomodeset\n"
    end))
end

local function probe(path)
    T.ok(path:match("^/efi/%l+/"))
    return path:find("/void/") and 200 or 100
end

local plain, locked = menu(), menu("def")
local running = locked:match("cmdline: ([^\n]+)")
local room = 1048576 + 400
local function fails(reason, ...)
    local ok, err = pcall(...)
    T.ok(not ok)
    T.contains(tostring(err), reason)
end

S.test("every system can check encrypted and plain entries, including basic graphics", function()
    for _, text in ipairs({plain, locked}) do
        for args in text:gmatch("cmdline: ([^\n]+)") do
            T.contains(check.menu(text, args, room, probe), "8 Limine entries")
        end
    end
    fails("bytes free", check.menu, locked, running, room - 1, probe)
end)

S.test("reject missing, duplicated, crossed and misdirected entries", function()
    local function bad(text, reason)
        fails(reason, check.menu, text, running, room, probe)
    end
    bad(locked:gsub("# tam%-bud kernels void: start.-# tam%-bud kernels void: end", ""), "missing menu")
    bad(locked .. locked, "invalid menu section")
    bad(locked:gsub("/gentoo/initramfs", "/void/initramfs"), "kernel paths")
    bad(locked:gsub("@alpine", "@arch"), "rootflags")
    bad(locked:gsub("rd.luks.uuid=def", "rd.luks.uuid=abc"), "rd.luks.uuid")
    bad(locked:gsub("nomodeset", "root=UUID=abc nomodeset"), "duplicate")
    bad(locked:gsub("root=UUID=abc", "root=UUID=def"), "incorrect root")
    bad(locked:gsub("/Arch Linux %(basic graphics%).-nomodeset", ""), "missing basic graphics")
    bad(locked:gsub("/Arch Linux", "/Void Linux"), "wrong menu title")
    bad(plain, "cryptdevice")
end)

S.test("a drive with one system needs that part of the menu and no other", function()
    local one = pack.menu_config({ systems[2] }, "abc", nil, "def")
    T.eq(systems[2].rootstock, "alpine")
    one = one:gsub("/([^\n]+)\n    cmdline: ([^\n]+)\n", function(title, args)
        local files = "    protocol: linux\n    path: boot():/alpine/vmlinuz-1\n"
            .. "    module_path: boot():/alpine/initramfs-1.img\n    cmdline: " .. args
        return "/" .. title .. "\n" .. files .. "\n/" .. title .. " (basic graphics)\n" .. files .. " nomodeset\n"
    end)
    local args = one:match("cmdline: ([^\n]+)")
    local paths = {}
    local function look(path) paths[#paths + 1] = path; return 100 end
    T.contains(check.menu(one, args, room, look, { "alpine" }, "/mnt/other"), "2 Limine entries")
    T.eq(paths[1], "/mnt/other/alpine/vmlinuz-1")
    -- A system that is on the drive may not be lost from the menu.
    fails("missing menu section void", check.menu, one, args, room, probe, { "alpine", "void" })
    fails("missing menu section arch", check.menu, one, args, room, probe)

    local function has(...)
        local set = {}
        for _, name in ipairs({ ... }) do set["/efi/" .. name] = true end
        return function(path) return set[path] == true end
    end
    T.eq(table.concat(check.installed("/efi", has("alpine")), " "), "alpine")
    T.eq(table.concat(check.installed("/efi", has("gentoo", "arch", "other")), " "), "arch gentoo")
    fails("no system", check.installed, "/efi", has())
end)

S.test("reject incomplete files, including a cut after intact early microcode", function()
    T.with_tempdir(function(dir)
        local path = dir .. "/file"
        local function write(data)
            local file <close> = assert(io.open(path, "wb"))
            assert(file:write(data))
        end
        local function record(name)
            local header = "070701" .. ("0"):rep(88) .. ("%08x"):format(#name + 1) .. "00000000"
            return header .. name .. ("\0"):rep(1 + (-(111 + #name) % 4))
        end
        fails("file", check.inspect, path, "linux")
        write("bad")
        fails("header", check.inspect, path, "linux")
        local first = record("TRAILER!!!") .. ("\0"):rep(512)
        write(first)
        fails("incomplete", check.inspect, path, "initramfs")
        write(first .. record("init"))
        fails("incomplete", check.inspect, path, "initramfs")
        write(first .. record("init") .. record("TRAILER!!!"))
        T.ok(check.inspect(path, "initramfs") > 512)
    end)
end)
return S
