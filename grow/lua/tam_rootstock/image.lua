-- Plan the drive that holds all four rootstocks, and the room needed to build
-- one image of it. Nothing here writes to a drive or a folder.
local drive = require("tam_rootstock.drive")
local luks = require("tam_rootstock.luks")
local M = {}

local MiB = 1024 * 1024
local GiB = 1024 * MiB

M.rootstocks = { "arch", "alpine", "void", "gentoo" }
M.boot = 4 * GiB
-- An encrypted drive is a computer's own, and is never partitioned again.
M.encrypted_boot = 8 * GiB
M.loader = 16 * MiB
-- Kernels kept for each rootstock: the current one, the one before, and one
-- more while an update is being written.
M.kept = 3
M.swap = 4096 -- MiB, shared by the four
M.root_minimum = 8 * GiB

-- Kernel sizes are the files in the packages bosgame retained on 2026-12-23
-- (Arch 7.3.8, Alpine 7.3.10, Void musl 6.18.70). Gentoo's two sizes are from
-- its first image. The other three initramfs sizes are estimates.
local initramfs = 256 * MiB
M.kernels = {
    arch = { kernel = 17469952, initramfs = initramfs },
    alpine = { kernel = 15386112, initramfs = initramfs },
    void = { kernel = 14877184, initramfs = initramfs },
    gentoo = { kernel = 23157744, initramfs = 38018568 },
}

-- Room to build one system and compress it, estimated from the 6 GB of a
-- grown Gentoo system.
M.build_root = 7 * GiB
M.build_image = 3 * GiB

local function gib(bytes) return ("%.1f GiB"):format(bytes / GiB) end

-- Bytes the boot partition must hold, loader included.
function M.boot_need(kernels)
    local total = M.loader
    for _, name in ipairs(M.rootstocks) do
        local set = assert(kernels[name], "no kernel size for " .. name)
        total = total + M.kept * (set.kernel + set.initramfs)
    end
    return total
end

function M.check_boot(size, kernels)
    local need = M.boot_need(kernels)
    -- FAT keeps some of the partition for itself.
    local usable = size - size // 50
    assert(need <= usable, ("the boot partition is too full: the four kernel folders need %s and it holds %s")
        :format(gib(need), gib(usable)))
    return need
end

function M.layout(chosen, swap_mib, encrypt)
    local boot = encrypt and M.encrypted_boot or M.boot
    local taken = boot + 2 * MiB + (encrypt and luks.header or 0)
    local swap = math.tointeger(tonumber(swap_mib))
    assert(swap and swap >= 512, "swap must be 512 MiB or more")
    local need = taken + swap * MiB + #M.rootstocks * M.root_minimum
    assert(chosen.size >= need, ("%s is too small for four systems: it holds %s and they need %s")
        :format(chosen.path, gib(chosen.size), gib(need)))
    local subvolumes = {}
    for _, name in ipairs(M.rootstocks) do subvolumes[#subvolumes + 1] = "@" .. name end
    subvolumes[#subvolumes + 1] = "@swap"
    return {
        partitions = table.concat({
            "label: gpt",
            ('size=%dM, type=U, name="TAM_BOOT"'):format(boot // MiB),
            'type=L, name="TAM_ROOTS"',
        }, "\n") .. "\n",
        subvolumes = subvolumes,
        boot = boot,
        encrypt = encrypt,
        swap = swap * MiB,
        shared = chosen.size - taken,
        boot_need = M.check_boot(boot, M.kernels),
    }
end

-- The mount that holds a folder: the longest mount point above it, and of
-- equals the last one listed.
function M.mount(mountinfo, folder)
    local found
    for line in mountinfo:gmatch("[^\n]+") do
        local point, options = line:match("^%d+ %d+ %S+ %S+ (%S+) (%S+)")
        local kind, super = line:match(" %- (%S+) %S+ (%S+)")
        if point and kind then
            point = point:gsub("\\(%d%d%d)", function(octal) return string.char(tonumber(octal, 8)) end)
            local above = point == "/" or folder == point or folder:sub(1, #point + 1) == point .. "/"
            if above and (not found or #point >= #found.point) then
                found = { point = point, kind = kind, options = options .. "," .. super }
            end
        end
    end
    return assert(found, "no mount holds " .. folder)
end

local units = { k = 1024, m = MiB, g = GiB }

local function bytes(text)
    local number, unit = tostring(text):match("^(%d+)([kmg]?)$")
    return number and math.tointeger(tonumber(number)) * (units[unit] or 1)
end

-- What this user may still write. A tmpfs with user quotas stops one user
-- before it is full. The kernel lists the limit only when it was a mount
-- option; systemd otherwise sets 80 % of the size. What others have written
-- is counted against the user too, so this errs on the low side.
function M.space(mount, total, available)
    if mount.kind ~= "tmpfs" or not ("," .. mount.options .. ","):find(",usrquota", 1, true) then
        return available, "free space"
    end
    local limit = bytes(mount.options:match("usrquota_block_hardlimit=(%w+)")) or total * 4 // 5
    local left = math.max(0, limit - (total - available))
    if left < available then return left, "your quota" end
    return available, "free space"
end

function M.measure(folder, root)
    local quoted = drive.quote(folder)
    local pipe = assert(io.popen("cd " .. quoted .. " 2>/dev/null && pwd -P"))
    local real = pipe:read("l")
    pipe:close()
    assert(real, "--work is not a folder: " .. folder)
    local file = assert(io.open((root or "") .. "/proc/self/mountinfo", "rb"))
    local mountinfo = file:read("a")
    file:close()
    pipe = assert(io.popen("df -Pk " .. drive.quote(real)))
    local report = pipe:read("a")
    pipe:close()
    local total, available = report:match("\n%S+%s+(%d+)%s+%d+%s+(%d+)")
    assert(total, "df did not report the room in " .. real)
    return M.space(M.mount(mountinfo, real), math.tointeger(tonumber(total)) * 1024,
        math.tointeger(tonumber(available)) * 1024)
end

function M.check_space(folder, room, limit)
    local need = M.build_root + M.build_image
    assert(room >= need, ("%s has room for %s (%s); building one system needs %s")
        :format(folder, gib(room), limit, gib(need)))
    return need
end

function M.describe(chosen, plan, work, room, limit)
    return table.concat({
        ("Drive %s: %s, %s, serial %s."):format(chosen.path, chosen.model, gib(chosen.size), chosen.serial),
        ("Partition 1: FAT, %s, Limine and a kernel folder for each of %s."):format(gib(plan.boot),
            table.concat(M.rootstocks, ", ")),
        ("  The kernels need %s, with %d kept for each. Initramfs sizes are estimates.")
            :format(gib(plan.boot_need), M.kept),
        ("Partition 2: %sBtrfs, %s, with subvolumes %s."):format(plan.encrypt and "encrypted " or "", gib(plan.shared),
            table.concat(plan.subvolumes, " ")),
        ("  The four systems share it. %s of it is swap, in @swap."):format(gib(plan.swap)),
        ("Building: one system at a time in %s, which needs %s of the %s there (%s).")
            :format(work, gib(M.build_root + M.build_image), gib(room), limit),
    }, "\n")
end

-- Every check, then the plan as text. The drive is checked first, so a wrong
-- or busy drive is named before anything else.
function M.preview(options, root)
    local chosen = drive.select(drive.list(root), options)
    local plan = M.layout(chosen, options.swap or M.swap, options.encrypt)
    assert(options.work, "name the folder to build in: --work is missing")
    local room, limit = M.measure(options.work, root)
    M.check_space(options.work, room, limit)
    return M.describe(chosen, plan, options.work, room, limit)
end

return M
