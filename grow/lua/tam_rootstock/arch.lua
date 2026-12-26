-- Arch Linux with pacman and systemd, placed below a target folder for an
-- image. The builder is a running Arch system with a ready pacman keyring.
local quote = require("tam_rootstock.drive").quote
local source = require("tam_rootstock.source")
local gentoo = require("tam_rootstock.gentoo")
local M = {}

M.title = "Arch Linux"
M.official = "https://geo.mirror.pkgbuild.com"
M.tools = {}
M.limine = gentoo.limine
M.admin_group = "wheel"
-- Where the menu script goes. arch-kernels, run by pacman, calls it.
M.kernel_hook = "/usr/local/lib/tam-bud/limine-menu"
M.kernels_script = "/usr/local/lib/tam-bud/arch-kernels"

-- Broadcom's driver, from which the BCM4322 Wi-Fi firmware is cut. A mirror
-- or USB folder holds it under distfiles; Arch's own sites do not.
M.broadcom = {
    path = "distfiles/broadcom-wl-6.30.163.46.tar.bz2",
    member = "broadcom-wl-6.30.163.46.wl_apsta.o",
}

-- What an image needs before Grow runs. binutils, gcc and make are for the
-- compiler test and tam-moon. There is no base-devel.
M.packages = { "base", "linux", "linux-firmware", "amd-ucode", "intel-ucode", "mkinitcpio",
    "btrfs-progs", "cryptsetup", "dosfstools", "openssh", "curl", "git", "networkmanager", "wpa_supplicant",
    "wireless-regdb", "iw", "efibootmgr", "sudo", "b43-fwcutter", "binutils", "gcc", "make",
    "lua", "procps-ng" }

-- The local packages Grow's Arch desktop needs. See tamlinux packaging/arch.
M.local_packages = { "chromium-tamlinux", "ibus-tamlinux" }

M.server_files = { "/etc/pacman.d/mirrorlist" }
function M.server(base)
    return "Server = " .. base:gsub("/+$", "") .. "/$repo/os/$arch\n"
end

-- hooks: pacman -r reads /etc/pacman.d/hooks on the builder, not below the
-- target, unless it is told where.
function M.pacman_conf(base, hooks)
    local server = M.server(base)
    return "[options]\nArchitecture = x86_64\nSigLevel = Required DatabaseOptional\n"
        .. (hooks and "HookDir = " .. hooks .. "\n" or "")
        .. "DisableSandbox\n[core]\n" .. server .. "[extra]\n" .. server
end

-- What its initramfs needs to ask for the passphrase of an encrypted drive.
M.unlock = "cryptdevice=UUID=%s:tam-roots"

-- No autodetect: the image starts on computers other than the builder.
M.initcpio = "MODULES=(btrfs)\n"
    .. "HOOKS=(base udev microcode modconf kms keyboard keymap block encrypt filesystems fsck)\n"

-- tam-bud names each kernel and initramfs by version, so that the menu can
-- hold more than one. This replaces mkinitcpio's own pacman hooks.
M.kernels_text = [=[
#!/bin/sh
# Copy each installed kernel to /boot, make its initramfs, list them in the menu.
set -eu
for image in /usr/lib/modules/*/vmlinuz; do
    [ -f "$image" ] || continue
    dir=${image%/vmlinuz}
    version=${dir##*/}
    cp "$image" "/boot/vmlinuz-$version"
    mkinitcpio -k "$version" -g "/boot/initramfs-$version.img"
done
for image in /boot/vmlinuz-*; do
    version=${image##*/vmlinuz-}
    [ -f "/usr/lib/modules/$version/vmlinuz" ] ||
        rm -f "/boot/vmlinuz-$version" "/boot/initramfs-$version.img"
done
# During a build there is no menu yet.
if [ -r /etc/tam-bud-boot ] || [ -f /boot/limine.conf ]; then /usr/local/lib/tam-bud/limine-menu; fi
]=]

M.hook = [[
[Trigger]
Type = Path
Operation = Install
Operation = Upgrade
Operation = Remove
Target = usr/lib/modules/*/vmlinuz
Target = usr/lib/initcpio/*
Target = usr/lib/firmware/*

[Action]
Description = Updating kernels, initramfs and the Limine menu
When = PostTransaction
Exec = ]] .. M.kernels_script .. "\n"

local function packages_in(folder)
    local pipe = assert(io.popen("ls -1 " .. quote(folder) .. " 2>/dev/null"))
    local found = {}
    for name in pipe:lines() do
        if name:match("%.pkg%.tar%.zst$") then found[#found + 1] = name end
    end
    pipe:close()
    return found
end

-- One built file for each local package, or a refusal before anything is run.
function M.local_files(folder)
    assert(folder, "name the folder of built local packages: --local-packages is missing")
    local present, files = packages_in(folder), {}
    for _, wanted in ipairs(M.local_packages) do
        local matches = {}
        for _, name in ipairs(present) do
            if name:match("^" .. wanted:gsub("%-", "%%-") .. "%-%d") then matches[#matches + 1] = name end
        end
        assert(#matches == 1, ("%s must hold exactly one %s package, and holds %d")
            :format(folder, wanted, #matches))
        files[#files + 1] = folder .. "/" .. matches[1]
    end
    return files
end

-- What a new image starts. NetworkManager hands name lookups to systemd-resolved,
-- and /etc/resolv.conf points at it from the first start, so without it no name
-- resolves.
M.services = "NetworkManager.service sshd.service systemd-timesyncd.service systemd-resolved.service"

function M.place(ctx)
    local run, get, target = ctx.run, ctx.source, ctx.target
    local work = target .. "/var/tmp/tam-bud"
    run("mkdir -p " .. work .. " " .. target .. "/var/lib/pacman " .. target .. "/var/log "
        .. target .. "/var/cache/pacman/pkg")
    local conf = work .. "/pacman.conf"
    local file = assert(io.open(conf, "wb"))
    assert(file:write(M.pacman_conf(get.base, target .. "/etc/pacman.d/hooks/")))
    assert(file:close())
    local pacman = ("pacman -r %s --config %s --cachedir %s/var/cache/pacman/pkg"
        .. " --gpgdir /etc/pacman.d/gnupg --noconfirm "):format(target, conf, target)

    ctx.step("Install the Arch base system")
    run(pacman .. "-Sy filesystem")
    run("mkdir -p " .. target .. "/etc/pacman.d/hooks " .. target .. "/etc/mkinitcpio.conf.d "
        .. target .. "/usr/local/lib/tam-bud")
    for _, name in ipairs({ "90-mkinitcpio-install.hook", "60-mkinitcpio-remove.hook" }) do
        run(("ln -sf /dev/null %s/etc/pacman.d/hooks/%s"):format(target, name))
    end
    ctx.write("/etc/mkinitcpio.conf.d/tam-bud.conf", M.initcpio)
    ctx.write("/etc/pacman.d/hooks/95-tam-kernels.hook", M.hook)
    ctx.write(M.kernels_script, M.kernels_text)
    run("chmod 755 " .. target .. M.kernels_script)
    ctx.enter()
    run(pacman .. "-S --needed " .. table.concat(M.packages, " "))
    -- The downloads would double what the build needs; the scrub drops them anyway.
    run("rm -rf " .. target .. "/var/cache/pacman/pkg/*")
    -- The menu lists kernels by version; without these no restore could start.
    run("ls " .. target .. "/boot/vmlinuz-[0-9]* " .. target .. "/boot/initramfs-[0-9]*.img")
    ctx.chroot("for i in /boot/initramfs-[0-9]*.img; do lsinitcpio $i | grep -q bin/cryptsetup || exit 1; done")

    ctx.step("Cut the Broadcom Wi-Fi firmware")
    get.get(M.broadcom.path, work .. "/broadcom-wl.tar.bz2")
    run(("tar xjf %s/broadcom-wl.tar.bz2 -C %s"):format(work, work))
    ctx.chroot("b43-fwcutter -w /usr/lib/firmware /var/tmp/tam-bud/" .. M.broadcom.member)

    -- pacman inside the new system uses the same files while Grow runs.
    if not get.official then ctx.share_source() end
    ctx.write("/etc/pacman.d/mirrorlist", M.server(get.official and get.base
        or ctx.inside_url(""):match("^(.-)/*$")))
    ctx.chroot("pacman-key --init && pacman-key --populate archlinux")
    ctx.write("/etc/locale.conf", "LANG=C.UTF-8\n")
    ctx.chroot("systemctl enable " .. M.services)
    run("rm -rf " .. work)
end

-- Before Grow looks for its browser and portal, install the local ones.
function M.before_grow(ctx, options)
    local inside = "/var/tmp/tam-local"
    ctx.run("mkdir -p " .. ctx.target .. inside)
    local names = {}
    for _, path in ipairs(M.local_files(options.local_packages)) do
        ctx.run(("cp %s %s%s/"):format(quote(path), ctx.target, inside))
        names[#names + 1] = inside .. "/" .. path:match("[^/]+$")
    end
    ctx.chroot("pacman -U --noconfirm " .. table.concat(names, " "))
    ctx.run("rm -rf " .. ctx.target .. inside)
end

function M.grow_packages(ctx)
    ctx.run("pacman -S --noconfirm --needed lua")
end

-- Change what starts next time, and leave the running network alone.
function M.desktop_services(ctx)
    ctx.run("usermod -aG video " .. ctx.user)
    ctx.write(gentoo.graphics_file, gentoo.graphics)
end

return M
