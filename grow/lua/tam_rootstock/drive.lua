-- Find, check, partition and format the drive that will hold Tamlinux.
-- Plain Lua 5.4 or 5.5 with no native modules: this runs on live systems.
local M = {}

local function trim(text) return (text:gsub("^%s+", ""):gsub("%s+$", "")) end

local function read(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local text = file:read("a")
    file:close()
    return text
end

function M.quote(text) return "'" .. tostring(text):gsub("'", "'\\''") .. "'" end

local function lines(command)
    local pipe = assert(io.popen(command))
    local found = {}
    for line in pipe:lines() do found[#found + 1] = line end
    pipe:close()
    return found
end

local function names(directory) return lines("ls -1 " .. M.quote(directory) .. " 2>/dev/null") end

-- /dev/sda + 1 is /dev/sda1; /dev/nvme0n1 + 1 is /dev/nvme0n1p1.
function M.partition(drive, number)
    return drive .. (drive:match("%d$") and "p" or "") .. number
end

local function serial(sys, name, real)
    local text = read(sys .. "/block/" .. name .. "/device/serial")
    if text and trim(text) ~= "" then return trim(text) end
    -- SCSI and SATA: page 0x80 is a four-byte header, then the serial.
    local page = read(sys .. "/block/" .. name .. "/device/vpd_pg80")
    if page and #page > 4 then
        local value = trim((page:sub(5):gsub("%z", "")))
        if value ~= "" then return value end
    end
    -- USB: the serial belongs to a parent device.
    local parent = real
    while parent and parent:find("/usb%d") do
        text = read(parent .. "/serial")
        if text and trim(text) ~= "" then return trim(text) end
        parent = parent:match("^(.*)/[^/]+$")
    end
    return "none"
end

-- Every way a drive can be busy: a mount, swap, or a mapping such as LUKS.
local function uses(sys, proc, name, parts)
    local found = {}
    local numbers, devices = {}, {}
    for _, item in ipairs(parts) do
        local base = sys .. "/block/" .. name .. (item == name and "" or "/" .. item)
        numbers[trim(read(base .. "/dev") or "")] = item
        devices["/dev/" .. item] = item
        for _, holder in ipairs(names(base .. "/holders")) do
            found[#found + 1] = item .. " is used by " .. holder
        end
    end
    for line in (read(proc .. "/self/mountinfo") or ""):gmatch("[^\n]+") do
        local number, point = line:match("^%d+ %d+ (%S+) %S+ (%S+)")
        local source = line:match(" %- %S+ (%S+)")
        local item = numbers[number] or devices[source]
        if item then found[#found + 1] = item .. " is mounted at " .. point end
    end
    for line in (read(proc .. "/swaps") or ""):gmatch("[^\n]+") do
        local item = devices[line:match("^%S+")]
        if item then found[#found + 1] = item .. " is swap" end
    end
    return found
end

function M.list(root)
    root = root or ""
    local sys, proc = root .. "/sys", root .. "/proc"
    local drives = {}
    for _, name in ipairs(names(sys .. "/block")) do
        local base = sys .. "/block/" .. name
        local real = lines("readlink -f " .. M.quote(base))[1] or base
        local size = (tonumber(read(base .. "/size") or "") or 0) * 512
        if size > 0 and not real:find("/virtual/", 1, true) and not name:match("^sr%d") then
            local parts = { name }
            for _, item in ipairs(names(base)) do
                if read(base .. "/" .. item .. "/partition") then parts[#parts + 1] = item end
            end
            drives[#drives + 1] = {
                path = "/dev/" .. name,
                size = math.tointeger(size),
                model = trim((read(base .. "/device/model") or "unknown"):gsub("%s+", " ")),
                serial = serial(sys, name, real),
                usb = real:find("/usb%d") ~= nil,
                read_only = trim(read(base .. "/ro") or "0") == "1",
                partitions = #parts - 1,
                uses = uses(sys, proc, name, parts),
            }
        end
    end
    return drives
end

-- The drive Fred approved is named by path, size and serial. All must match.
function M.select(drives, wanted)
    for _, field in ipairs({ "drive", "size", "serial" }) do
        assert(wanted[field], "name the drive exactly: --" .. field .. " is missing")
    end
    for _, drive in ipairs(drives) do
        if drive.path == wanted.drive then
            assert(drive.size == math.tointeger(tonumber(wanted.size)),
                ("%s is %d bytes, not %s"):format(drive.path, drive.size, wanted.size))
            assert(drive.serial == wanted.serial,
                ("%s has serial %s, not %s"):format(drive.path, drive.serial, wanted.serial))
            assert(not drive.read_only, drive.path .. " is read-only")
            assert(#drive.uses == 0, drive.path .. " is in use: " .. table.concat(drive.uses, "; "))
            return drive
        end
    end
    error("no such drive: " .. wanted.drive, 0)
end

M.minimum = 12 * 1024 ^ 3

function M.layout(drive, swap_mib)
    assert(drive.size >= M.minimum, ("%s is too small: %.1f GB, at least 12.9 GB needed")
        :format(drive.path, drive.size / 1e9))
    local swap = math.tointeger(tonumber(swap_mib))
    assert(swap and swap >= 512 and swap * 1024 * 1024 < drive.size / 2, "swap must be 512 MiB or more, and under half the drive")
    return table.concat({
        "label: gpt",
        'size=1G, type=U, name="TAM_BOOT"',
        ('size=%dM, type=S, name="TAM_SWAP"'):format(swap),
        'type=L, name="TAM_ROOT"',
    }, "\n") .. "\n"
end

-- Erases the drive. run(command, input) must raise on failure.
function M.format(drive, layout, run)
    run("sfdisk -q --wipe always --wipe-partitions always " .. drive.path, layout)
    if #lines("command -v udevadm") > 0 then run("udevadm settle") end
    local boot, swap, root = M.partition(drive.path, 1), M.partition(drive.path, 2), M.partition(drive.path, 3)
    run("mkfs.fat -F 32 -n TAM_BOOT " .. boot)
    run("mkswap -q -L TAM_SWAP " .. swap)
    run("mkfs.ext4 -q -F -L TAM_ROOT -m 1 " .. root)
    return { boot = boot, swap = swap, root = root }
end

function M.uuid(partition)
    local value = lines("blkid -c /dev/null -s UUID -o value " .. partition)[1]
    assert(value and value:match("^[%x-]+$"), "no filesystem UUID on " .. partition)
    return value
end

return M
