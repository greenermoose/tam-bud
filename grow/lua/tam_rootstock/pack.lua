-- Build one rootstock with Tamlinux already grown into a compressed image, and
-- write such images to a drive that holds all four rootstocks.
local drive = require("tam_rootstock.drive")
local source = require("tam_rootstock.source")
local tools = require("tam_rootstock.tools")
local prepare = require("tam_rootstock.prepare")
local layout = require("tam_rootstock.image")
local luks = require("tam_rootstock.luks")
local quote = drive.quote
local M = {}

M.builder = "tambuild"
M.target = "/mnt/tamlinux"
M.files = { "info", "root.tar.zst", "boot.tar", "BOOTX64.EFI" }
M.restore_tools = { "sfdisk", "blkid", "mkfs.fat", "mkfs.btrfs", "btrfs", "tar", "zstd", "sha256sum" }

local tar = "tar --numeric-owner --xattrs --xattrs-include='*.*' --acls"

-- Nothing that names one computer or one person, and nothing only the build
-- needed, may be in an image. Paths are inside the new system.
M.scrub = [[
rm -rf /var/tmp/* /tmp/* /var/cache/distfiles/* /var/cache/binpkgs/* /var/cache/binhost/*
rm -rf /root/.cache /root/.ssh /root/.bash_history /root/.gitconfig
rm -f /etc/ssh/ssh_host_* /etc/machine-id /var/lib/dbus/machine-id /etc/resolv.conf
rm -rf /var/lib/dhcpcd/* /var/lib/NetworkManager/* /var/lib/seedrng/* /var/lib/misc/random-seed
rm -f /etc/NetworkManager/system-connections/*
find /var/log -type f -delete
usermod -p '!' root
]]

-- What differs between systems outside their own module: cleaning up after
-- Grow, extra things to scrub, and the identity a restored drive gets.
M.systems = {
    gentoo = {
        after_grow = "umount /var/db/repos/gentoo",
        -- plugdev may save networks; video may set the screen's brightness.
        groups = "plugdev,video",
        identity = function(ctx, hostname)
            -- The swap file is on a subvolume, so swap must wait for the mounts.
            ctx.append("/etc/conf.d/swap", 'rc_before="!localmount"\nrc_need="localmount"\n')
            ctx.write("/etc/conf.d/hostname", 'hostname="' .. hostname .. '"\n')
        end,
        keys = "dbus-uuidgen --ensure=/etc/machine-id && mkdir -p /var/lib/dbus"
            .. " && cp /etc/machine-id /var/lib/dbus/machine-id && ssh-keygen -q -A",
    },
    arch = {
        -- pacman's local signing key is identity too. gpg leaves agents running.
        scrub = "gpgconf --homedir /etc/pacman.d/gnupg --kill all\n"
            .. "rm -rf /etc/pacman.d/gnupg /var/cache/pacman/pkg/* /var/lib/systemd/random-seed"
            .. " /var/lib/systemd/credential.secret\n",
        groups = "video",
        keys = "systemd-machine-id-setup && ssh-keygen -q -A && pacman-key --init"
            .. " && pacman-key --populate archlinux && gpgconf --homedir /etc/pacman.d/gnupg --kill all",
    },
    alpine = {
        scrub = "rm -rf /var/cache/apk/*\n",
        groups = "plugdev,video",
        -- Its /lib is a folder of its own, not a link into /usr.
        modules = "/lib/modules",
        identity = function(ctx)
            -- The swap file is on a subvolume, so swap must wait for the mounts.
            ctx.append("/etc/conf.d/swap", 'rc_before="!localmount"\nrc_need="localmount"\n')
        end,
        keys = "dbus-uuidgen --ensure=/etc/machine-id && mkdir -p /var/lib/dbus"
            .. " && cp /etc/machine-id /var/lib/dbus/machine-id && ssh-keygen -q -A",
    },
    void = require("tam_rootstock.void").system,
}

function M.check_build(options)
    assert(M.systems[options.rootstock], "image build works for gentoo, arch, alpine and void, not "
        .. tostring(options.rootstock))
    if options.rootstock == "arch" then
        local folder = options.local_packages
        assert(folder and folder:match("^/[%w._/-]+$"),
            "--local-packages needs the plain absolute path of the built local packages")
    end
    assert(options.work, "name the folder to build in: --work is missing")
    assert(options.out, "name the folder for the image: --out is missing")
    for _, path in ipairs({ options.work, options.out }) do
        assert(path:match("^/[%w._/-]+$") and not (path .. "/"):find("/../", 1, true),
            "--work and --out need plain absolute paths")
    end
    assert(not options.ref or options.ref:match("^[%w][%w._/-]*$"), "--ref is not a Git revision")
    assert(not options.jobs or options.jobs:match("^[1-9]%d?$"), "--jobs needs a number from 1 to 99")
end

-- The command that grows Tamlinux inside the new system.
function M.grow_command(options, env)
    local words = {}
    -- Grow on Arch, Alpine and Void is for image builds only so far.
    if options.rootstock ~= "gentoo" then words[#words + 1] = "TAM_IMAGE=1" end
    if env and env ~= "" then words[#words + 1] = "TAM_SOURCE=" .. quote(env) end
    words[#words + 1] = "sh /opt/tam-bud/grow/start.sh grow --user " .. M.builder .. " --apply"
    if options.ref then words[#words + 1] = "--ref " .. options.ref end
    if options.git_base then words[#words + 1] = "--git-base " .. quote(options.git_base) end
    if options.jobs then words[#words + 1] = "--jobs " .. options.jobs end
    return table.concat(words, " ")
end

function M.describe_build(options)
    return table.concat({
        ("Build a %s image: its base system, then Tamlinux %s."):format(options.stock.title, options.ref or "from the main branch"),
        ("Packages come from %s."):format(options.source.base),
        ("It builds in %s and writes the image to %s."):format(options.work, options.out),
        "It changes no drive.",
    }, "\n")
end

local function capture(command)
    local pipe = assert(io.popen(command))
    local text = pipe:read("a")
    assert(pipe:close(), "failed: " .. command)
    return (text:gsub("%s+$", ""))
end

local function report(reason)
    return (tostring(reason):gsub("^[^\n]-%.lua:%d+: ", ""))
end

function M.build(options, log)
    local stock = options.stock
    local run = prepare.runner(log)
    assert(capture("id -u") == "0", "run this as root")
    local wanted = { "tar", "curl", "zstd", "sha256sum" }
    for _, name in ipairs(stock.tools) do wanted[#wanted + 1] = name end
    local system = M.systems[options.rootstock]
    -- A wrong package folder must stop the build before it starts.
    if stock.local_files then stock.local_files(options.local_packages) end
    tools.ensure(options.name, wanted, run)
    local target = options.work .. "/root"
    local out = options.out
    assert(not os.execute("test -e " .. quote(target)), target .. " is left from an earlier build; remove it first")
    assert(not os.execute("test -e " .. quote(out .. "/SHA256SUMS")), out .. " already holds an image")

    local build = { source = options.source, stock = stock, hostname = "tamlinux", bud = options.bud }
    local ctx, release = prepare.context(build, target, run, log)
    ctx.image = true
    local step = ctx.step
    local ok, reason = xpcall(function()
        run(("mkdir -p %s %s"):format(quote(target), quote(out)))
        -- A mount of its own, so that inside it the new system has a root.
        run(("mount --bind %s %s && mount --make-private %s"):format(target, target, target))
        run(("mkdir -p %s/boot %s/etc"):format(target, target))
        function ctx.save_fstab() ctx.write("/etc/fstab", ctx.extra_fstab or "") end
        stock.place(ctx)
        ctx.save_fstab()
        step("Test the compiler and C library in the new system")
        ctx.chroot(tools.compiler_test)
        run(("install -D -m 755 %s %s"):format(quote(options.bud .. "/grow/limine-menu.sh"), target .. stock.kernel_hook))
        prepare.put_bud(ctx, build)

        if stock.before_grow then
            step("Install the local packages")
            stock.before_grow(ctx, options)
        end

        step("Grow Tamlinux in the new system")
        ctx.chroot("useradd -m -s /bin/bash -G " .. stock.admin_group .. " " .. M.builder)
        run("cp -L /etc/resolv.conf " .. target .. "/etc/resolv.conf")
        local env = os.getenv("TAM_SOURCE")
        if options.source.kind == "usb" then
            ctx.share_source()
            env = "/var/tmp/tam-source-image"
            run(("mkdir -p %s%s && mount --bind %s %s%s"):format(target, env, quote(os.getenv("TAM_SOURCE")), target, env))
        end
        ctx.chroot(M.grow_command(options, env))
        local commit = ctx.capture("git -C /opt/tamlinux rev-parse HEAD"):gsub("%s+$", "")

        step("Remove the build account, identity and caches")
        ctx.chroot("userdel -r " .. M.builder)
        if system.after_grow then ctx.chroot(system.after_grow) end
        if options.source.kind == "usb" then
            run(("umount %s/var/tmp/tam-source-image && rmdir %s/var/tmp/tam-source-image"):format(target, target))
            run(("umount %s/var/tmp/tam-source && rmdir %s/var/tmp/tam-source"):format(target, target))
        end
        ctx.chroot(M.scrub .. (system.scrub or ""))
        -- A mirror used for the build is not where this system updates from.
        if stock.server then
            ctx.write(stock.server_file or "/etc/pacman.d/mirrorlist", stock.server(stock.official))
        end
        local used = capture("du -sxk " .. quote(target) .. " --exclude=proc --exclude=sys --exclude=dev | cut -f1")
        local kernels = ctx.capture("ls " .. (system.modules or "/usr/lib/modules")):gsub("%s+", " ")
        local boot = capture("du -sk " .. quote(target .. "/boot") .. " | cut -f1")
        release()

        step("Get Limine")
        local limine = options.work .. "/limine.tar.xz"
        if options.source.official then
            run("curl -fL --retry 3 -sS -o " .. limine .. " " .. stock.limine.url)
        else
            options.source.get(stock.limine.path, limine)
        end
        source.check("sha256", limine, stock.limine.sha256)
        run(("mkdir -p %s/limine && tar xJf %s -C %s/limine"):format(options.work, limine, options.work))
        run(("cp $(find %s/limine -name BOOTX64.EFI) %s/BOOTX64.EFI"):format(options.work, out))

        step("Pack the system")
        run(("%s -C %s -cf %s/boot.tar boot"):format(tar, target, out))
        run(("%s --one-file-system -C %s --exclude='./boot/*' -cf - . | zstd -q -T0 -10 -o %s/root.tar.zst")
            :format(tar, target, out))
        local file = assert(io.open(out .. "/info", "wb"))
        assert(file:write(table.concat({
            "rootstock=" .. options.rootstock,
            "product=" .. commit,
            "kernel=" .. kernels:gsub("%s+$", ""),
            "installed_kib=" .. used,
            "boot_kib=" .. boot,
            -- Its start-up files can ask for the passphrase of an encrypted drive.
            "unlocks=luks2",
            "",
        }, "\n")))
        assert(file:close())
        run(("cd %s && sha256sum %s >SHA256SUMS"):format(quote(out), table.concat(M.files, " ")))
    end, os.getenv("TAM_DEBUG") and debug.traceback or report)
    release()
    if not ok then
        error(tostring(reason) .. "\nNo image was made. Remove " .. target .. " before trying again.", 0)
    end
    run("rm -rf --one-file-system " .. quote(target) .. " " .. quote(options.work .. "/limine") .. " "
        .. quote(options.work .. "/limine.tar.xz"))
end

-- Every file the image must hold, checked before any drive is touched. With
-- unchecked, only SHA256SUMS and info need be there: a preview for images that
-- are not copied to this computer yet.
function M.read_image(folder, unchecked)
    assert(folder, "name the folder holding the image: --image is missing")
    local sums = {}
    local text = source.read(folder .. "/SHA256SUMS")
    for sum, name in text:gmatch("(%x+) [ *]([%w._-]+)\n") do sums[name] = sum end
    for _, name in ipairs(M.files) do
        assert(sums[name], folder .. "/SHA256SUMS does not list " .. name)
        if not unchecked then source.check("sha256", folder .. "/" .. name, sums[name]) end
    end
    local info = {}
    for key, value in source.read(folder .. "/info"):gmatch("([%w_]+)=([^\n]*)") do info[key] = value end
    local known
    for _, name in ipairs(layout.rootstocks) do known = known or name == info.rootstock end
    assert(known, folder .. " does not say which rootstock it holds")
    assert(info.product and info.product:match("^%x+$"), folder .. " does not name its Tamlinux commit")
    return info
end

-- Every image for one drive, in the order of the layout: each rootstock once,
-- and all from the same Tamlinux commit.
function M.read_images(folders, unchecked)
    assert(folders and #folders > 0, "name the folder holding an image: --image is missing")
    local found, product = {}, nil
    for _, folder in ipairs(folders) do
        local info = M.read_image(folder, unchecked)
        assert(M.systems[info.rootstock], "restoring a " .. info.rootstock .. " image is not built yet")
        local other = found[info.rootstock]
        if other then error("two images hold " .. info.rootstock .. ": " .. other.folder .. " and " .. folder, 0) end
        assert(not product or info.product == product, folder .. " was built from Tamlinux "
            .. info.product:sub(1, 12) .. ", not " .. (product or ""):sub(1, 12))
        product = info.product
        info.folder = folder
        found[info.rootstock] = info
    end
    local images = {}
    for _, name in ipairs(layout.rootstocks) do images[#images + 1] = found[name] end
    return images
end

-- The images and the swap file must fit the drive planned for them.
function M.check_room(plan, images)
    local installed, boot = 0, layout.loader
    for _, info in ipairs(images) do
        local root, kernels = math.tointeger(tonumber(info.installed_kib)), math.tointeger(tonumber(info.boot_kib))
        assert(root and kernels, info.folder .. " does not say how large it is")
        installed, boot = installed + root * 1024, boot + kernels * 1024
    end
    assert(installed + plan.swap < plan.shared, ("the images need %.1f GiB with swap, and the drive has %.1f GiB")
        :format((installed + plan.swap) / 2 ^ 30, plan.shared / 2 ^ 30))
    assert(boot <= plan.boot - plan.boot // 50, ("the images' boot files need %.1f GiB"):format(boot / 2 ^ 30))
end

-- An image from before encryption would start and never ask for a passphrase.
function M.check_encrypt(images)
    for _, info in ipairs(images) do
        assert(info.unlocks == "luks2", info.folder .. " cannot start from an encrypted drive; build that image again")
    end
end

-- The whole menu of a new drive: a marked part for each system it will hold.
-- locked is the UUID of the encrypted partition, if there is one.
function M.menu_config(images, uuid, extra, locked)
    local parts = { "timeout: 3\n" }
    for _, info in ipairs(images) do
        local words = {}
        if locked then words[1] = info.stock.unlock:format(locked) end
        words[#words + 1] = info.stock.cmdline
        words[#words + 1] = extra
        parts[#parts + 1] = M.menu_entry(info.rootstock, info.stock.title, uuid, table.concat(words, " "))
    end
    return table.concat(parts, "\n")
end

function M.fstab(ids, name, extra)
    local lines = {
        ("UUID=%s / btrfs noatime,subvol=@%s 0 0"):format(ids.root, name),
        ("UUID=%s /efi vfat noatime,umask=0077 0 2"):format(ids.boot),
        ("/efi/%s /boot none bind 0 0"):format(name),
        ("UUID=%s /swap btrfs noatime,subvol=@swap 0 0"):format(ids.root),
        "/swap/swapfile none swap sw 0 0",
    }
    return table.concat(lines, "\n") .. "\n" .. (extra or "")
end

-- One rootstock's part of limine.conf. No resume: the four share one swap
-- file, and one system must never wake another's memory.
function M.menu_entry(name, title, uuid, extra)
    local cmdline = ("root=UUID=%s rootflags=subvol=@%s ro noresume"):format(uuid, name)
    if extra and extra ~= "" then cmdline = cmdline .. " " .. extra end
    return ("# tam-bud kernels %s: start\n/%s\n    cmdline: %s\n# tam-bud kernels %s: end\n")
        :format(name, title, cmdline, name)
end

function M.describe_restore(chosen, plan, images, options)
    local lines = {
        ("This ERASES %s: %s, %.1f GB, serial %s, %d partition(s).")
            :format(chosen.path, chosen.model, chosen.size / 1e9, chosen.serial, chosen.partitions),
        ("It then holds a shared boot partition and %sBtrfs with %s.")
            :format(plan.encrypt and "an encrypted " or "", table.concat(plan.subvolumes, " ")),
    }
    if plan.encrypt then
        lines[#lines + 1] = "The boot partition is not encrypted. Every start asks for one passphrase,"
        lines[#lines + 1] = "and without it nothing on the encrypted partition can be read again."
    end
    for _, info in ipairs(images) do
        lines[#lines + 1] = ("Image for @%s: %s, Tamlinux %s, %s."):format(info.rootstock,
            info.stock.title, info.product:sub(1, 12), options.unchecked and "not copied yet" or "checked")
    end
    lines[#lines + 1] = ("Computer name %s, regular user %s."):format(options.hostname, options.user)
    lines[#lines + 1] = prepare.zone_line(options.timezone)
    return table.concat(lines, "\n")
end

-- Read the system back from the drive itself and compare it with its image.
-- The caller must have dropped the file cache first.
function M.compare_root(image, target)
    return ("zstd -q -dc %s/root.tar.zst | %s -C %s -df -"):format(quote(image), tar, quote(target))
end

-- FAT keeps no owners or modes, so only the contents of boot files count.
-- tar runs cmp in its own folder, not the one -C names.
function M.compare_boot(image, target)
    return ([=[t=$(readlink -f %s/boot.tar) && cd %s && tar -xf "$t" --to-command='cmp - "$TAR_FILENAME"']=])
        :format(quote(image), quote(target))
end

M.forget_cache = "sync && echo 3 >/proc/sys/vm/drop_caches"

-- A new system's own keys, regular user and passwords.
local function new_people(options, info, log)
    return function(ctx, system)
        ctx.chroot(system.keys)
        local account = { stock = info.stock }
        for key, value in pairs(options) do account[key] = account[key] or value end
        prepare.accounts(ctx, account, log)
        ctx.chroot("usermod -aG " .. system.groups .. " " .. options.user)
    end
end

-- Unpack one image into its subvolume and give it an identity and people. how:
-- menu, the text of a new drive's whole menu, which also installs Limine;
-- subvolume and folder, when they are not named after the system yet; conf, a
-- copy of the menu to change; and people(ctx, system).
function M.place(options, info, ids, roots, boot, log, how)
    local stock, name = info.stock, info.rootstock
    local menu, folder = how.menu, how.folder or name
    local system = M.systems[name]
    local run = prepare.runner(log)
    local target = M.target
    local image = quote(info.folder)
    local build = { source = { kind = "network" }, stock = stock, hostname = options.hostname }
    local ctx, release = prepare.context(build, target, run, log)
    local step = ctx.step

    local ok, reason = xpcall(function()
        prepare.mount(target, "noatime,subvol=" .. (how.subvolume or "@" .. name), roots, run)

        step("Unpack " .. stock.title)
        run(("zstd -q -dc %s/root.tar.zst | %s -C %s -xpf -"):format(image, tar, target))
        -- Before anything changes the new system or mounts over a folder of it.
        step("Read " .. stock.title .. " back from the drive")
        run(M.forget_cache)
        run(M.compare_root(info.folder, target))
        run(("mkdir -p %s/efi %s/boot %s/swap && mount -t vfat -o umask=0077 %s %s/efi"):format(target, target, target, boot, target))
        run(("mkdir -p %s/efi/%s %s/efi/EFI/BOOT && mount --bind %s/efi/%s %s/boot")
            :format(target, folder, target, target, folder, target))
        -- FAT holds no owners, modes or links to restore.
        run(("tar --no-same-owner --no-same-permissions -C %s -xf %s/boot.tar"):format(target, image))
        if menu then
            run(("cp %s/BOOTX64.EFI %s/efi/EFI/BOOT/BOOTX64.EFI"):format(image, target))
        end
        run(M.forget_cache)
        run(M.compare_boot(info.folder, target))
        if menu then
            run(("cmp %s/BOOTX64.EFI %s/efi/EFI/BOOT/BOOTX64.EFI"):format(image, target))
            ctx.write("/efi/limine.conf", menu)
        end

        step("Give " .. stock.title .. " its own identity")
        local extra = source.read(target .. "/etc/fstab")
        ctx.write("/etc/fstab", M.fstab(ids, name, extra))
        ctx.write("/etc/hostname", options.hostname .. "\n")
        if system.identity then system.identity(ctx, options.hostname) end
        prepare.set_zone(target, options.timezone, run, log)
        ctx.enter()
        how.people(ctx, system)
        if options.bud then prepare.put_bud(ctx, options) end

        step("Add " .. stock.title .. " to the Limine menu")
        ctx.write("/etc/tam-bud-boot", ("name=%s\nconf=/efi/limine.conf\n"):format(name))
        if how.conf then
            ctx.chroot(("cp /efi/limine.conf %s && TAM_CONF=%s %s"):format(how.conf, how.conf, stock.kernel_hook))
        else ctx.chroot(stock.kernel_hook) end
        run("rm -f " .. target .. "/etc/resolv.conf")
    end, os.getenv("TAM_DEBUG") and debug.traceback or report)
    release()
    assert(ok, reason)
end

-- The commands a restore needs.
function M.needs(options)
    local wanted = { table.unpack(M.restore_tools) }
    if options.encrypt then wanted[#wanted + 1] = luks.tool end
    return wanted
end

function M.restore(options, images, log)
    local run = prepare.runner(log)
    local target = M.target
    tools.ensure(options.name, M.needs(options), run)
    -- Look again: the drive may have changed since the plan was shown.
    local chosen = drive.select(drive.list(), options)
    local plan = layout.layout(chosen, options.swap, options.encrypt)
    M.check_room(plan, images)
    local passphrase
    if options.encrypt then
        M.check_encrypt(images)
        luks.ready(run)
        local path = options.passphrase_file
        passphrase = path and luks.read(path) or luks.ask(log)
    end
    local function step(text) log("== " .. text) end
    local top = target .. ".top"

    local ok, reason = pcall(function()
        run(tools.batch_writes)
        step("Partition and format " .. chosen.path)
        run("sfdisk -q --wipe always --wipe-partitions always " .. chosen.path, plan.partitions)
        if os.execute("command -v udevadm >/dev/null") then run("udevadm settle") end
        local boot, roots = drive.partition(chosen.path, 1), drive.partition(chosen.path, 2)
        run("mkfs.fat -F 32 -n TAM_BOOT " .. boot)
        local ids = { boot = drive.uuid(boot) }
        if options.encrypt then
            step("Encrypt " .. roots)
            luks.format(roots, passphrase, run)
            ids.locked = drive.uuid(roots)
            roots = luks.open(roots, passphrase, run)
        end
        run("mkfs.btrfs -q -f -L TAM_ROOTS " .. roots)
        ids.root = drive.uuid(roots)
        run(("mkdir -p %s && mount -o noatime %s %s"):format(top, roots, top))
        for _, subvolume in ipairs(plan.subvolumes) do
            run(("btrfs -q subvolume create %s/%s"):format(top, subvolume))
        end
        run(("btrfs filesystem mkswapfile --size %d %s/@swap/swapfile"):format(plan.swap, top))
        run("umount " .. top .. " && rmdir " .. top)

        local menu = M.menu_config(images, ids.root, options.cmdline, ids.locked)
        for index, info in ipairs(images) do
            M.place(options, info, ids, roots, boot, log,
                { menu = index == 1 and menu or nil, people = new_people(options, info, log) })
        end
        if options.encrypt then luks.close(run) end
    end)
    os.execute("mountpoint -q " .. top .. " && umount " .. top)
    if not ok then
        if options.encrypt then luks.abandon() end
        error(report(reason) .. "\n" .. chosen.path .. " is not ready. Fix the cause and restore again.", 0)
    end
end

return M
