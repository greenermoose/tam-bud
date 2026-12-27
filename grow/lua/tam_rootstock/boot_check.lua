-- Read-only checks for a drive made by image restore, with one to four systems.
local image = require("tam_rootstock.image")
local replace = require("tam_rootstock.replace")
local source = require("tam_rootstock.source")
local drive = require("tam_rootstock.drive")
local M = {}
local stocks = {}
for _, name in ipairs(image.rootstocks) do stocks[name] = require("tam_rootstock." .. name) end

-- Initramfs images can have several uncompressed newc archives (including
-- microcode) before a compressed one. An intact first archive is not enough.
local function archive(file, path)
    local offset, inside, init = 0, false, false
    local function check(ok)
        assert(ok, path .. " has an incomplete or unsupported initramfs")
        return ok
    end
    while true do
        assert(file:seek("set", offset))
        local header = file:read(110)
        if not header then
            check(not inside and init)
            return
        end
        if not inside and header:byte() == 0 then
            local block = header .. (file:read(65536) or "")
            offset = offset + ((block:find("[^%z]") or #block + 1) - 1)
        elseif header:sub(1, 6) == "070701" then
            check(#header == 110 and header:match("^%x+$"))
            local size = check(tonumber(header:sub(55, 62), 16))
            local n = check(tonumber(header:sub(95, 102), 16))
            check(n > 0 and n <= 4096)
            local name = check(file:read(n))
            check(#name == n and name:byte(n) == 0)
            inside = name ~= "TRAILER!!!\0"
            check(inside or size == 0)
            if name == "init\0" or name == "./init\0" then init = true end
            offset = offset + ((110 + n + 3) & ~3) + ((size + 3) & ~3)
        else
            local tool = header:sub(1, 4) == "\x28\xb5\x2f\xfd" and "zstd"
                or header:sub(1, 2) == "\x1f\x8b" and "gzip"
                or header:sub(1, 6) == "\xfd7zXZ\0" and "xz"
            check(not inside and tool)
            check(os.execute(("tail -c +%d %s | %s -qt"):format(offset + 1, drive.quote(path), tool)))
            return
        end
    end
end

function M.inspect(path, kind)
    local file <close> = assert(io.open(path, "rb"))
    local bytes = assert(file:seek("end"))
    if kind == "initramfs" then
        archive(file, path)
    else
        assert(file:seek("set", kind == "linux" and 514 or 0))
        local magic = kind == "linux" and "HdrS" or "MZ"
        assert(file:read(#magic) == magic, path .. " has no " .. kind .. " header")
    end
    return bytes
end

-- Compare with the system that actually started, even if the menu has
-- since lost every unlock argument.
local function settings(line)
    local result = {}
    for word in line:gmatch("%S+") do
        local key = word:match("^([^=]+)=")
        if key and (key == "root" or key == "rootflags" or key == "cryptdevice"
            or key == "cryptroot" or key == "cryptdm" or key == "rd.luks.uuid") then
            assert(not result[key], "duplicate kernel setting " .. key)
            result[key] = word
        end
    end
    return result
end

-- installed names the systems on the drive; each needs its part of the menu.
function M.menu(text, running, free, probe, installed, efi)
    efi = efi or "/efi"
    local boot = settings(running)
    local root = assert(boot.root and boot.root:match("^root=UUID=([%x%-]+)$"), "missing root UUID")
    local lock = (boot.cryptdevice or boot.cryptroot or boot["rd.luks.uuid"] or "")
        :match("=([%x%-]+):?$") or (boot.cryptdevice or ""):match("UUID=([%x%-]+):tam%-roots$")
    assert(lock or not (boot.cryptdevice or boot.cryptroot or boot["rd.luks.uuid"]), "unknown unlock settings")
    local seen, sizes, basic = {}, {}, {}
    local name, entry, count, largest = nil, nil, 0, 0
    local function finish()
        if not entry then return end
        local version = (entry.path or ""):match("^boot%(%):/" .. name .. "/vmlinuz%-([%w.+_%-]+)$")
        assert(version and entry.protocol == "linux" and entry.module_path ==
            "boot():/" .. name .. "/initramfs-" .. version .. ".img", name .. " has inconsistent kernel paths")
        if not seen[name] then
            assert(entry.title == stocks[name].title, name .. " has the wrong menu title")
            seen[name] = version
        elseif not basic[name] then
            assert(entry.title == stocks[name].title .. " (basic graphics)" and version == seen[name]
                and (entry.cmdline or ""):match(" nomodeset$"), name .. " has an invalid basic graphics entry")
            basic[name] = true
        else
            assert(entry.title == stocks[name].title .. ", Linux " .. version, name .. " has the wrong fallback title")
        end
        local actual = settings(entry.cmdline or "")
        local unlock = lock and stocks[name].unlock:format(lock) or ""
        local expected = settings("root=UUID=" .. root .. " rootflags=subvol=@" .. name .. " " .. unlock)
        for _, pair in ipairs({{actual, expected}, {expected, actual}}) do
            for k, v in pairs(pair[1]) do
                assert(pair[2][k] == v, name .. " has incorrect " .. k)
            end
        end
        local function size(value, kind)
            local path = efi .. value:sub(8)
            if not sizes[path] then sizes[path] = probe(path, kind) end
            return sizes[path]
        end
        largest = math.max(largest, size(entry.path, "linux") + size(entry.module_path, "initramfs"))
        entry, count = nil, count + 1
    end
    for line in text:gmatch("[^\n]+") do
        local id, mark = line:match("^# tam%-bud kernels (%l+): (%l+)$")
        if mark == "start" then
            assert(not name and stocks[id] and not seen[id], "invalid menu section " .. id)
            name = id
        elseif mark == "end" then
            finish()
            assert(name == id and seen[id], "empty or mismatched menu section " .. id)
            assert(basic[id], id .. " is missing basic graphics")
            name = nil
        elseif line:sub(1, 1) == "/" then
            finish()
            assert(name, "entry outside the menu sections")
            entry = { title = line:sub(2) }
        elseif not line:match("^#") and not line:match("^timeout: %d+$") then
            local key, value = line:match("^%s*([%w_]+):%s*(.+)$")
            assert(entry and key and not entry[key], "unexpected menu line " .. line)
            entry[key] = value
        end
    end
    assert(not name, "unclosed menu section")
    for _, id in ipairs(installed or image.rootstocks) do assert(seen[id], "missing menu section " .. id) end
    -- Keep room for another pair as large as the biggest installed one,
    -- plus a MiB for FAT rounding and a new menu.
    local need = largest + 1048576
    assert(free >= need, ("/efi has %d bytes free, needs %d"):format(free, need))
    return ("%d Limine entries checked, %d MiB free on /efi, %d MiB required")
        :format(count, free // 1048576, (need + 1048575) // 1048576)
end

function M.mounts()
    local here = replace.running()
    local mounts = {}
    for line in source.read("/proc/self/mountinfo"):gmatch("[^\n]+") do
        local dev, top, point = line:match("^%d+ %d+ (%S+) (%S+) (%S+)")
        if point and line:find(" - vfat ", 1, true) then mounts[point] = dev .. top end
    end
    assert(mounts["/efi"] and mounts["/boot"] == mounts["/efi"] .. here.name,
        "/efi and /boot must mount the shared boot partition and this system's folder")
    return here
end

-- The systems on the drive: those with a kernel folder on the boot partition.
function M.installed(efi, exists)
    exists = exists or function(path) return os.execute("test -d " .. drive.quote(path)) == true end
    local found = {}
    for _, name in ipairs(image.rootstocks) do
        if exists(efi .. "/" .. name) then found[#found + 1] = name end
    end
    assert(#found > 0, "no system has a kernel folder in " .. efi)
    return found
end

-- Without other, check the drive this system started from. For another drive,
-- other holds where its boot partition is mounted (efi) and the kernel
-- settings that open its file system (running).
function M.run(other)
    if not other then M.mounts() end
    local efi = other and other.efi or "/efi"
    local pipe = assert(io.popen("df -Pk " .. efi))
    local free, point = pipe:read("a"):match("%s(%d+)%s+%d+%%%s+(%S+)%s*$")
    assert(pipe:close() and free and point == efi, "cannot measure " .. efi)
    M.inspect(efi .. "/EFI/BOOT/BOOTX64.EFI", "EFI")
    return M.menu(source.read(efi .. "/limine.conf"), other and other.running or source.read("/proc/cmdline"),
        tonumber(free) * 1024, M.inspect, M.installed(efi), efi)
end

return M
