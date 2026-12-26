-- Prepare a drive: partition it, place a rootstock, install Limine.
local drive = require("tam_rootstock.drive")
local source = require("tam_rootstock.source")
local tools = require("tam_rootstock.tools")
local quote = drive.quote
local M = {}

M.target = "/mnt/tamlinux"
local base_tools = { "sfdisk", "blkid", "mkswap", "mkfs.fat", "mkfs.ext4", "tar", "curl" }

-- The time zone of the computer doing the install, or nil if it has none set.
function M.here_zone(link, file)
    if link == nil then
        local pipe = assert(io.popen("readlink /etc/localtime 2>/dev/null"))
        link = pipe:read("a")
        pipe:close()
    end
    if file == nil then
        local handle = io.open("/etc/timezone", "rb")
        if handle then file = handle:read("a"); handle:close() end
    end
    local zone = link:match("zoneinfo/([^\n]+)") or (file or ""):match("^%s*([^\n]-)%s*\n")
    return zone and (zone:gsub("^posix/", ""))
end

-- A zone name goes into shell commands, so only plain ones are accepted.
function M.check_zone(zone)
    local rest = zone:gsub("[%w_+-]+/", "")
    assert(rest:match("^[%w_+-]+$"), "--timezone needs a name like Europe/Paris")
    return zone
end

-- Set the zone of the system below root. A system without that zone's data
-- stays on UTC; that does not stop an install.
function M.set_zone(root, zone, run, log)
    if not zone then return end
    local data = "/usr/share/zoneinfo/" .. zone
    if not os.execute("test -f " .. quote(root .. data)) then
        log("No time zone data for " .. zone .. " in the new system, so it starts on UTC.")
        return
    end
    run(("ln -sfn %s %s/etc/localtime"):format(data, quote(root)))
    run(("echo %s >%s/etc/timezone"):format(zone, quote(root)))
end

function M.zone_line(zone)
    return zone and "Time zone " .. zone .. "."
        or "No time zone is set here, so the new system starts on UTC. Name one with --timezone."
end

function M.check_names(options)
    local host, user = options.hostname, options.user
    assert(host and #host <= 63 and host:match("^%l[%l%d-]*$"), "--hostname needs small letters, digits and dashes")
    assert(user and #user <= 32 and user:match("^%l[%l%d_-]*$"), "--user needs small letters, digits, _ and -")
    assert(user ~= "root", "--user is your regular account; root is set up as well")
    assert(not (options.cmdline or ""):find("[%c]"), "--cmdline must be one line")
    options.timezone = options.timezone or M.here_zone()
    if options.timezone then M.check_zone(options.timezone) end
end

-- The start of limine.conf. limine-menu.sh fills in the kernels between the
-- marks, now and after every kernel update.
function M.limine_config(title, uuid, extra)
    local cmdline = "root=UUID=" .. uuid .. " ro" .. (extra and extra ~= "" and " " .. extra or "")
    return "timeout: 3\n\n"
        .. "# After each kernel update, tam-bud writes the lines between the marks again.\n"
        .. "# It copies the title and the cmdline of the first entry. Put other systems\n"
        .. "# below the end mark.\n"
        .. "# tam-bud kernels: start\n/" .. title .. "\n    cmdline: " .. cmdline .. "\n"
        .. "# tam-bud kernels: end\n"
end

function M.runner(log)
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

M.save = write

-- What a rootstock needs to work on a system placed below target: its files,
-- commands run inside it, and letting go of its mounts afterwards.
function M.context(options, target, run, log)
    local function step(text) log("== " .. text) end
    local ctx = { run = run, step = step, source = options.source, target = target, hostname = options.hostname }
    local shared = target .. "/var/tmp/tam-source"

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
        -- A computer with no network may have none.
        run("test ! -e /etc/resolv.conf || cp -L /etc/resolv.conf " .. target .. "/etc/resolv.conf")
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
        if ctx.swap_on then os.execute("swapoff " .. ctx.swap_on) end
        -- Deepest mounts first. Leaves nothing of the new drive in use.
        os.execute(("awk -v t=%s '$2 == t || index($2, t \"/\") == 1 {print $2}' /proc/mounts | sort -r | while read -r p; do umount \"$p\" 2>/dev/null || umount -l \"$p\"; done"):format(target))
    end
    return ctx, release
end

-- Private: systemd repeats mounts to services with their own view of the files.
-- What is mounted on top of this, such as /sys, would stay there after release
-- and keep the drive in use.
function M.mount(target, options, device, run)
    run(("mkdir -p %s && mount -o %s %s %s && mount --make-private %s"):format(target, options, device, target, target))
end

-- Passwords and keys for root and the regular user.
function M.accounts(ctx, options, log)
    local stock = options.stock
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
end

function M.bud_help(bud)
    for _, path in ipairs({ "docs/install-help.txt", "grow/install-help.txt" }) do
        local file <close> = io.open(bud .. "/" .. path, "rb")
        if file then return path end
    end
    error("cannot find the installation help beside grow/start.sh", 0)
end

function M.put_bud(ctx, options)
    local target, run = ctx.target, ctx.run
    local help = options.bud .. "/" .. M.bud_help(options.bud)
    run("rm -rf " .. target .. "/opt/tam-bud/grow")
    run(("mkdir -p %s/opt/tam-bud/docs && cp -r %s %s/opt/tam-bud/ && cp %s %s/opt/tam-bud/docs/")
        :format(target, quote(options.bud .. "/grow"), target, quote(help), target))
    run(("cp %s %s/opt/tam-bud/"):format(quote(options.bud .. "/VERSION"), target))
    run(("chown -R 0:0 %s/opt/tam-bud && chmod -R u=rwX,go=rX %s/opt/tam-bud"):format(target, target))
    run(("install -m 755 %s/opt/tam-bud/grow/update.sh %s/usr/bin/tam-image-update"):format(target, target))
end

function M.describe(chosen, options, stock)
    return table.concat({
        ("This ERASES %s: %s, %.1f GB, serial %s, %d partition(s).")
            :format(chosen.path, chosen.model, chosen.size / 1e9, chosen.serial, chosen.partitions),
        ("It then holds: 1 GB boot (Limine), %d MB swap, and %s on the rest."):format(options.swap, stock.title),
        ("Files come from %s."):format(options.source.base),
        ("Computer name %s, regular user %s."):format(options.hostname, options.user),
        M.zone_line(options.timezone),
    }, "\n")
end

function M.run(options, log)
    local stock = options.stock
    local run = M.runner(log)
    local target = M.target
    assert(os.execute("test -d /sys/firmware/efi") or options.allow_bios,
        "this computer started without UEFI, and tam-bud sets up UEFI drives only")
    local wanted = {}
    for _, name in ipairs(base_tools) do wanted[#wanted + 1] = name end
    for _, name in ipairs(stock.tools) do wanted[#wanted + 1] = name end
    tools.ensure(options.name, wanted, run)

    -- Look again: the drive may have changed since the plan was shown.
    local chosen = drive.select(drive.list(), options)
    local ctx, release = M.context(options, target, run, log)
    local step = ctx.step

    local ok, reason = xpcall(function()
        run(tools.batch_writes)
        step("Partition and format " .. chosen.path)
        local parts = drive.format(chosen, drive.layout(chosen, options.swap), run)
        run("swapon " .. parts.swap)
        ctx.swap_on = parts.swap
        local ids = { boot = drive.uuid(parts.boot), swap = drive.uuid(parts.swap), root = drive.uuid(parts.root) }
        -- noinit_itable: do not fill in empty file tables in the background.
        M.mount(target, "noatime,noinit_itable", parts.root, run)
        run(("mkdir -p %s/boot %s/etc && mount -o umask=0077 %s %s/boot"):format(target, target, parts.boot, target))
        function ctx.save_fstab()
            ctx.write("/etc/fstab", ("UUID=%s / ext4 noatime,noinit_itable 0 1\nUUID=%s /boot vfat noatime,umask=0077 0 2\n"
                .. "UUID=%s none swap sw 0 0\n%s"):format(ids.root, ids.boot, ids.swap, ctx.extra_fstab or ""))
        end

        stock.place(ctx)
        ctx.save_fstab()
        ctx.write("/etc/hostname", options.hostname .. "\n")
        M.set_zone(target, options.timezone, run, log)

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
        ctx.write("/boot/limine.conf", M.limine_config(stock.title, ids.root, options.cmdline))
        run(("install -D -m 755 %s %s"):format(quote(options.bud .. "/grow/limine-menu.sh"), target .. stock.kernel_hook))
        ctx.chroot(stock.kernel_hook)

        step("Set up accounts")
        M.accounts(ctx, options, log)

        step("Put tam-bud on the new drive")
        M.put_bud(ctx, options)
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
