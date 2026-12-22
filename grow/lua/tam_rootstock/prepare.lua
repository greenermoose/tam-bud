-- Prepare a drive: partition it, place a rootstock, install Limine.
local drive = require("tam_rootstock.drive")
local source = require("tam_rootstock.source")
local tools = require("tam_rootstock.tools")
local quote = drive.quote
local M = {}

M.target = "/mnt/tamlinux"
local base_tools = { "sfdisk", "blkid", "mkswap", "mkfs.fat", "mkfs.ext4", "tar", "curl" }

function M.check_names(options)
    local host, user = options.hostname, options.user
    assert(host and #host <= 63 and host:match("^%l[%l%d-]*$"), "--hostname needs small letters, digits and dashes")
    assert(user and #user <= 32 and user:match("^%l[%l%d_-]*$"), "--user needs small letters, digits, _ and -")
    assert(user ~= "root", "--user is your regular account; root is set up as well")
    assert(not (options.cmdline or ""):find("[%c]"), "--cmdline must be one line")
end

-- Kernel and initramfs file names on the boot partition, newest last.
function M.kernels(files)
    local have, found = {}, {}
    for _, name in ipairs(files) do have[name] = true end
    for _, name in ipairs(files) do
        local version = name:match("^vmlinuz%-(.+)$")
        for _, initramfs in ipairs(version and { "initramfs-" .. version .. ".img" } or {}) do
            if have[initramfs] then found[#found + 1] = { kernel = name, initramfs = initramfs } end
        end
    end
    table.sort(found, function(a, b) return a.kernel < b.kernel end)
    return found
end

-- Linux on x86 carries "HdrS" at byte 0x202. Without it, nothing will start.
function M.check_kernel(path)
    local file = assert(io.open(path, "rb"))
    file:seek("set", 0x202)
    local magic = file:read(4)
    file:close()
    assert(magic == "HdrS", path .. " is not a Linux kernel")
end

function M.limine_config(title, kernel, uuid, extra)
    local cmdline = "root=UUID=" .. uuid .. " ro" .. (extra and extra ~= "" and " " .. extra or "")
    local function entry(name, line)
        return ("/%s\n    protocol: linux\n    path: boot():/%s\n    module_path: boot():/%s\n    cmdline: %s\n")
            :format(name, kernel.kernel, kernel.initramfs, line)
    end
    return "timeout: 3\n\n" .. entry(title, cmdline) .. "\n"
        .. entry(title .. " (basic graphics)", cmdline .. " nomodeset")
end

local function runner(log)
    return function(command, input)
        log("  " .. command)
        if input then
            local pipe = assert(io.popen(command, "w"))
            pipe:write(input)
            assert(pipe:close(), "failed: " .. command)
        else
            assert(os.execute(command), "failed: " .. command)
        end
    end
end

local function write(path, text, mode)
    local file = assert(io.open(path, mode or "wb"))
    assert(file:write(text))
    assert(file:close())
end

function M.describe(chosen, options, stock)
    return table.concat({
        ("This ERASES %s: %s, %.1f GB, serial %s, %d partition(s).")
            :format(chosen.path, chosen.model, chosen.size / 1e9, chosen.serial, chosen.partitions),
        ("It then holds: 1 GB boot (Limine), %d MB swap, and %s on the rest."):format(options.swap, stock.title),
        ("Files come from %s."):format(options.source.base),
        ("Computer name %s, regular user %s."):format(options.hostname, options.user),
    }, "\n")
end

function M.run(options, log)
    local stock = options.stock
    local run = runner(log)
    local target = M.target
    assert(os.execute("test -d /sys/firmware/efi") or options.allow_bios,
        "this computer started without UEFI, and tam-bud sets up UEFI drives only")
    local wanted = {}
    for _, name in ipairs(base_tools) do wanted[#wanted + 1] = name end
    for _, name in ipairs(stock.tools) do wanted[#wanted + 1] = name end
    tools.ensure(options.name, wanted, run)

    -- Look again: the drive may have changed since the plan was shown.
    local chosen = drive.select(drive.list(), options)
    local function step(text) log("== " .. text) end
    local ctx = { run = run, step = step, source = options.source, target = target, hostname = options.hostname }
    local shared = target .. "/var/tmp/tam-source"
    local swap_on

    function ctx.write(path, text) write(target .. path, text) end
    function ctx.append(path, text) write(target .. path, text, "ab") end
    function ctx.fstab(line) ctx.extra_fstab = (ctx.extra_fstab or "") .. line .. "\n"; ctx.save_fstab() end
    local inside = "chroot " .. target .. " /usr/bin/env -i HOME=/root TERM=" .. quote(os.getenv("TERM") or "linux")
        .. " LANG=C.UTF-8 PATH=/usr/sbin:/usr/bin:/sbin:/bin /bin/sh -ec "
    function ctx.chroot(command, input) run(inside .. quote(command), input) end
    function ctx.capture(command)
        local pipe = assert(io.popen(inside .. quote(command)))
        local text = pipe:read("a")
        assert(pipe:close(), "failed: " .. command)
        return text
    end
    function ctx.enter()
        run("cp -L /etc/resolv.conf " .. target .. "/etc/resolv.conf")
        for _, name in ipairs({ "proc", "sys", "dev" }) do
            run(("mkdir -p %s/%s"):format(target, name))
        end
        run(("mount -t proc proc %s/proc"):format(target))
        run(("mount --rbind /sys %s/sys && mount --make-rslave %s/sys"):format(target, target))
        run(("mount --rbind /dev %s/dev && mount --make-rslave %s/dev"):format(target, target))
    end
    -- Let programs inside the new system read a USB source folder.
    function ctx.share_source()
        if options.source.kind ~= "usb" then return end
        run(("mkdir -p %s && mount --bind %s %s"):format(shared, quote(options.source.base), shared))
    end
    function ctx.inside_url(path)
        if options.source.kind == "usb" then return "file:///var/tmp/tam-source/" .. path end
        return options.source.url(path)
    end

    local function release()
        os.execute("sync")
        if swap_on then os.execute("swapoff " .. swap_on) end
        -- Deepest mounts first. Leaves nothing of the new drive in use.
        os.execute(("awk -v t=%s '$2 == t || index($2, t \"/\") == 1 {print $2}' /proc/mounts | sort -r | while read -r p; do umount \"$p\" 2>/dev/null || umount -l \"$p\"; done"):format(target))
    end

    local ok, reason = xpcall(function()
        run(tools.batch_writes)
        step("Partition and format " .. chosen.path)
        local parts = drive.format(chosen, drive.layout(chosen, options.swap), run)
        run("swapon " .. parts.swap)
        swap_on = parts.swap
        local ids = { boot = drive.uuid(parts.boot), swap = drive.uuid(parts.swap), root = drive.uuid(parts.root) }
        -- noinit_itable: do not fill in empty file tables in the background.
        run(("mkdir -p %s && mount -o noatime,noinit_itable %s %s"):format(target, parts.root, target))
        run(("mkdir -p %s/boot %s/etc && mount -o umask=0077 %s %s/boot"):format(target, target, parts.boot, target))
        function ctx.save_fstab()
            ctx.write("/etc/fstab", ("UUID=%s / ext4 noatime,noinit_itable 0 1\nUUID=%s /boot vfat noatime,umask=0077 0 2\n"
                .. "UUID=%s none swap sw 0 0\n%s"):format(ids.root, ids.boot, ids.swap, ctx.extra_fstab or ""))
        end

        stock.place(ctx)
        ctx.save_fstab()
        ctx.write("/etc/hostname", options.hostname .. "\n")

        step("Install Limine")
        local limine = target .. "/var/tmp/limine.tar.xz"
        if options.source.official then
            run("curl -fL --retry 3 -sS -o " .. limine .. " " .. stock.limine.url)
        else
            options.source.get(stock.limine.path, limine)
        end
        source.check("sha256", limine, stock.limine.sha256)
        run(("mkdir -p %s/boot/EFI/BOOT %s/var/tmp/limine && tar xJf %s -C %s/var/tmp/limine")
            :format(target, target, limine, target))
        run(("cp $(find %s/var/tmp/limine -name BOOTX64.EFI) %s/boot/EFI/BOOT/BOOTX64.EFI"):format(target, target))
        run(("rm -r %s %s/var/tmp/limine"):format(limine, target))
        local files = {}
        for name in ctx.capture("ls -1 /boot"):gmatch("[^\n]+") do files[#files + 1] = name end
        local kernels = M.kernels(files)
        assert(#kernels > 0, "no kernel with an initramfs in /boot")
        M.check_kernel(target .. "/boot/" .. kernels[#kernels].kernel)
        ctx.write("/boot/limine.conf", M.limine_config(stock.title, kernels[#kernels], ids.root, options.cmdline))

        step("Set up accounts")
        ctx.chroot(("useradd -m -s /bin/bash -G %s %s"):format(stock.admin_group, options.user))
        if options.password_file then
            ctx.chroot("chpasswd", source.read(options.password_file))
        else
            for _, name in ipairs({ "root", options.user }) do
                -- A refused or mistyped password must not undo the install.
                local tries = 0
                repeat
                    tries = tries + 1
                    assert(tries <= 10, "no password was set for " .. name)
                    log("Password for " .. name .. ":")
                until pcall(ctx.chroot, "passwd " .. name)
            end
        end
        for option, account in pairs({ ssh_key = options.user, root_ssh_key = "root" }) do
            if options[option] then
                ctx.chroot(("h=$(getent passwd %s | cut -d: -f6); umask 077; mkdir -p $h/.ssh;"
                    .. " cat >$h/.ssh/authorized_keys; chown -R %s: $h/.ssh"):format(account, account),
                    source.read(options[option]))
            end
        end

        step("Put tam-bud on the new drive")
        run(("mkdir -p %s/opt/tam-bud/docs && cp -r %s %s/opt/tam-bud/ && cp %s %s/opt/tam-bud/docs/")
            :format(target, quote(options.bud .. "/grow"), target, quote(options.bud .. "/docs/install-help.txt"), target))
        run(("chown -R 0:0 %s/opt/tam-bud && chmod -R u=rwX,go=rX %s/opt/tam-bud"):format(target, target))

        step("Test the compiler and C library on the new drive")
        ctx.chroot(tools.compiler_test)
        run("rm -f " .. target .. "/etc/resolv.conf")
    end, os.getenv("TAM_DEBUG") and debug.traceback or function(text)
        return (tostring(text):gsub("^[^\n]-%.lua:%d+: ", ""))
    end)
    release()
    if not ok then
        error(tostring(reason) .. "\n" .. chosen.path .. " is not ready. Fix the cause and run prepare again.", 0)
    end
end

return M
