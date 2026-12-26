-- Test for the commands a step needs, and get missing ones with the package
-- manager of the system that is running.
local M = {}

-- command = package name per system. false: the live system must have it.
local packages = {
    sfdisk = { arch = "util-linux", alpine = "sfdisk", void = "util-linux" },
    blkid = { arch = "util-linux", alpine = "blkid", void = "util-linux" },
    blockdev = { arch = "util-linux", alpine = "blockdev", void = "util-linux" },
    mkswap = { arch = "util-linux", alpine = "util-linux-misc", void = "util-linux" },
    ["mkfs.fat"] = { arch = "dosfstools", alpine = "dosfstools", void = "dosfstools" },
    ["mkfs.ext4"] = { arch = "e2fsprogs", alpine = "e2fsprogs", void = "e2fsprogs" },
    gpg = { arch = "gnupg", alpine = "gnupg", void = "gnupg" },
    gpgv = { arch = "gnupg", alpine = "gpgv", void = "gnupg" },
    curl = { arch = "curl", alpine = "curl", void = "curl" },
    tar = { arch = "tar", alpine = "tar", void = "tar" },
    xz = { arch = "xz", alpine = "xz", void = "xz" },
    git = { arch = "git", alpine = "git", void = "git" },
    make = { arch = "make", alpine = "make", void = "make" },
    cc = { arch = "gcc", alpine = "build-base", void = "gcc" },
    cryptsetup = { arch = "cryptsetup", alpine = "cryptsetup", void = "cryptsetup" },
    zstd = { arch = "zstd", alpine = "zstd", void = "zstd" },
}

local install = {
    arch = "pacman -S --noconfirm --needed ",
    alpine = "apk add ",
    void = "xbps-install -Sy ",
}

function M.present(command)
    return os.execute("command -v '" .. command .. "' >/dev/null 2>&1") == true
end

function M.missing(commands, present)
    local found = {}
    for _, command in ipairs(commands) do
        if not (present or M.present)(command) then found[#found + 1] = command end
    end
    return found
end

-- The install command for these missing tools, or nil and the reason.
function M.plan(stock, missing)
    local wanted, seen = {}, {}
    for _, command in ipairs(missing) do
        local entry = assert(packages[command], "no package known for " .. command)
        local name = entry[stock]
        if not name then return nil, command .. " is missing and " .. stock .. " cannot install it while running live" end
        if not seen[name] then seen[name] = true; wanted[#wanted + 1] = name end
    end
    return install[stock] .. table.concat(wanted, " ")
end

function M.ensure(stock, commands, run)
    local missing = M.missing(commands)
    if #missing == 0 then return end
    run(assert(M.plan(stock, missing)))
    missing = M.missing(commands)
    assert(#missing == 0, "still missing: " .. table.concat(missing, " "))
end

-- Collect more data in memory before writing it. A USB stick handles few
-- writes a second: with noinit_itable, this was about three times faster on one.
-- The setting lasts until the next restart. It only saves time, and a container
-- without root may not change it, so a refusal stops nothing.
M.batch_writes = "{ cd /proc/sys/vm && echo 40 >dirty_ratio && echo 25 >dirty_background_ratio"
    .. " && echo 9000 >dirty_expire_centisecs; } 2>/dev/null || echo 'The write settings stay as they are.'"

-- A compiler counts only if it can build and run a program, which also
-- proves the C library headers and linker are there.
M.compiler_test = [[
set -e
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
printf '#include <stdio.h>\nint main(void){puts("compiler works");return 0;}\n' >"$d/t.c"
cc -o "$d/t" "$d/t.c"
"$d/t"
make --version >/dev/null
]]

return M
