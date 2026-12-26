-- Alpine Linux with apk and OpenRC: musl, the long term kernel and Limine.
-- apk builds the new system from an empty folder; there is no stage to unpack.
local quote = require("tam_rootstock.drive").quote
local source = require("tam_rootstock.source")
local M = {}

M.title = "Alpine Linux"
M.official = "https://dl-cdn.alpinelinux.org/alpine"
M.release = "v3.25"
M.tools = { "xz" }
-- The same Limine release as the other rootstocks, so that they compare fairly.
M.limine = require("tam_rootstock.gentoo").limine
M.admin_group = "wheel"
-- pack puts limine-menu.sh here. The apk hook below calls it.
M.kernel_hook = "/usr/lib/tam-bud/limine-menu"
M.apk_hook = "/etc/apk/commit_hooks.d/95-tam-limine"
-- What its initramfs needs to ask for the passphrase of an encrypted drive.
M.unlock = "cryptroot=UUID=%s cryptdm=tam-roots"
-- Alpine's initramfs loads only what it is told to before it mounts the root.
M.cmdline = "modules=sd-mod,usb-storage,btrfs rootfstype=btrfs"

-- What Grow and the builder need before Grow adds Tamlinux's own packages.
M.base = {
    "alpine-base", "linux-lts", "mkinitfs", "amd-ucode", "intel-ucode",
    "btrfs-progs", "cryptsetup", "dosfstools", "sfdisk", "blkid", "zstd", "openssh", "curl", "git", "dhcpcd",
    "wireless-regdb", "b43-fwcutter", "shadow", "bash", "build-base", "linux-headers",
    "lua5.5", "lua5.5-dev", "util-linux-login", "runuser", "procps-ng", "coreutils",
    "eudev", "udev-init-scripts", "udev-init-scripts-openrc", "tzdata",
}

M.mkinitfs = 'features="ata base btrfs cryptsetup ext4 keymap kms mmc nvme scsi usb virtio"\n'

-- Firmware for hardware Arch does not install by default. amd-ucode is also a
-- package of its own, which M.base names.
local dropped_firmware = {
    "qcom", "mellanox", "mrvl", "libertas", "mwl8k", "mwlwifi",
    "qed", "qlogic", "netronome", "liquidio", "amd-ucode",
}

-- The packages to install in place of "linux-firmware", from the text of the
-- main repository's APKINDEX: all it requires, less the list above.
function M.firmware(index)
    local drop = {}
    for _, name in ipairs(dropped_firmware) do drop["linux-firmware-" .. name] = true end
    local requires
    for record in (index .. "\n\n"):gmatch("(.-)\n\n") do
        if ("\n" .. record .. "\n"):find("\nP:linux-firmware\n", 1, true) then
            requires = ("\n" .. record):match("\nD:([^\n]*)")
        end
    end
    assert(requires, "the index has no linux-firmware package")
    local names = {}
    for item in requires:gmatch("%S+") do
        local name = item:match("^(linux%-firmware%-[%w_%-]+)=")
        if name and drop[name] then drop[name] = nil
        elseif name then names[#names + 1] = name end
    end
    -- A renamed package must be noticed, not quietly installed again.
    assert(not next(drop), "no longer part of linux-firmware: " .. tostring(next(drop)))
    assert(#names > 50, "too few firmware packages")
    table.sort(names)
    return names
end

-- The Wi-Fi firmware for the Broadcom BCM4322, which no package may carry.
M.b43 = {
    name = "broadcom-wl-6.30.163.46",
    url = "http://www.lwfinger.com/b43-firmware/broadcom-wl-6.30.163.46.tar.bz2",
    sha256 = "a07c3b6b277833c7dbe61daa511f908cd66c5e2763eb7a0859abc36cd9335c2d",
}

-- Alpine always names its kernel vmlinuz-lts. limine-menu.sh wants the release
-- in the name, so give it that name after each apk change. The initramfs holds
-- firmware and is large, so it is moved: the boot partition is shared.
M.hook = [=[
#!/bin/sh
# Added by tam-bud. apk runs this before and after it changes packages.
set -eu
[ "${1:-}" != pre-commit ] || exit 0
boot=${TAM_BOOT:-/boot}
# Alpine's kernel trigger links /boot/boot to /boot. FAT cannot hold links.
[ ! -L "$boot/boot" ] || rm "$boot/boot"
release=$(cat "${TAM_RELEASE_FILE:-/usr/share/kernel/lts/kernel.release}")
[ -s "$boot/vmlinuz-lts" ] && { [ -s "$boot/initramfs-lts" ] || [ -s "$boot/initramfs-$release.img" ]; } || {
    echo "tam-bud: $boot has no kernel and initramfs. Is it mounted?" >&2
    exit 1
}
for old in "$boot"/vmlinuz-[0-9]*-lts; do
    [ -e "$old" ] || continue
    version=${old##*/vmlinuz-}
    [ "$version" = "$release" ] || rm -f "$old" "$boot/initramfs-$version.img"
done
cmp -s "$boot/vmlinuz-lts" "$boot/vmlinuz-$release" || {
    cp "$boot/vmlinuz-lts" "$boot/vmlinuz-$release.new"
    mv "$boot/vmlinuz-$release.new" "$boot/vmlinuz-$release"
}
# mkinitfs writes a new one under the old name; without one, keep what is there.
# The kernel takes CPU microcode only from the front of the initramfs, and the
# menu names a single file.
if [ -s "$boot/initramfs-lts" ]; then
    new=$boot/initramfs-$release.img.new
    for part in "$boot/amd-ucode.img" "$boot/intel-ucode.img" "$boot/initramfs-lts"; do
        [ ! -s "$part" ] || cat "$part"
    done >"$new"
    mv "$new" "$boot/initramfs-$release.img"
    rm "$boot/initramfs-lts"
fi
[ -e "${TAM_SETTINGS:-/etc/tam-bud-boot}" ] || exit 0
"${TAM_MENU:-/usr/lib/tam-bud/limine-menu}" "$release"
]=]

local function repositories(url)
    return url(M.release .. "/main") .. "\n" .. url(M.release .. "/community") .. "\n"
end

-- A computer without a set-up network would start with none. ntpd is BusyBox's
-- own, and sets the clock from the network.
M.services = {
    sysinit = { "devfs", "dmesg", "udev", "udev-trigger", "udev-settle" },
    boot = { "modules", "hwclock", "swap", "hostname", "sysctl", "bootmisc", "seedrng", "localmount", "fsck", "root" },
    default = { "udev-postmount", "dhcpcd", "sshd", "ntpd" },
    shutdown = { "mount-ro", "killprocs", "savecache" },
}

function M.place(ctx)
    local run, get, target = ctx.run, ctx.source, ctx.target
    local work = target .. "/var/tmp/tam-bud"
    run(("mkdir -p %s %s/etc/apk/keys %s/etc/mkinitfs"):format(work, target, target))
    run("cp /etc/apk/keys/*.pub " .. target .. "/etc/apk/keys/")

    ctx.step("Choose the firmware")
    local index = get.get(M.release .. "/main/x86_64/APKINDEX.tar.gz", work .. "/index.tar.gz")
    run(("tar xzOf %s APKINDEX >%s/APKINDEX"):format(index, work))
    local firmware = M.firmware(source.read(work .. "/APKINDEX"))

    ctx.step("Install Alpine " .. M.release .. " with its kernel and firmware")
    ctx.enter()
    local words = {}
    for _, list in ipairs({ M.base, firmware }) do
        for _, name in ipairs(list) do words[#words + 1] = name end
    end
    -- The host's apk fills the empty folder, checking each file's signature.
    run(("apk --root %s --keys-dir /etc/apk/keys --repositories-file /dev/null -X %s -X %s --no-cache"
        .. " --initdb add %s"):format(target, quote(get.url(M.release .. "/main")),
        quote(get.url(M.release .. "/community")), table.concat(words, " ")))
    ctx.write("/etc/apk/repositories", repositories(ctx.inside_url))

    ctx.step("Build the initramfs for any computer")
    ctx.write("/etc/mkinitfs/mkinitfs.conf", M.mkinitfs)
    ctx.chroot('mkinitfs -o /boot/initramfs-lts "$(cat /usr/share/kernel/lts/kernel.release)"')
    ctx.chroot("zcat /boot/initramfs-lts | cpio -t 2>/dev/null | grep -q sbin/cryptsetup")

    ctx.step("Keep the Limine menu's kernel names up to date")
    run("mkdir -p " .. target .. "/etc/apk/commit_hooks.d")
    ctx.write(M.apk_hook, M.hook)
    run("chmod 755 " .. target .. M.apk_hook)
    ctx.chroot(M.apk_hook .. " post-commit")

    ctx.step("Add the Wi-Fi firmware for the BCM4322")
    local archive = work .. "/b43.tar.bz2"
    if get.official then
        run("curl -fL --retry 3 -sS -o " .. quote(archive) .. " " .. M.b43.url)
    else
        get.get("distfiles/" .. M.b43.name .. ".tar.bz2", archive)
    end
    source.check("sha256", archive, M.b43.sha256)
    run(("tar xjf %s -C %s && mkdir -p %s/lib/firmware"):format(archive, work, target))
    ctx.chroot(("b43-fwcutter -w /lib/firmware /var/tmp/tam-bud/%s.wl_apsta.o >/dev/null"):format(M.b43.name))
    run("rm -rf " .. work)

    for level, names in pairs(M.services) do
        ctx.chroot(("for s in %s; do rc-update -q add $s %s; done"):format(table.concat(names, " "), level))
    end
    ctx.write("/etc/hostname", ctx.hostname .. "\n")
end

-- A mirror used for the build is not where this system updates from.
M.server_file = "/etc/apk/repositories"
M.server_files = { M.server_file }
function M.server(base)
    return repositories(function(path) return base:gsub("/+$", "") .. "/" .. path end)
end

-- Alpine's Chromium requires GTK. Repack the signed package without it, with
-- the recipe in the tamlinux checkout, signed by a key that is then removed.
M.chromium = [=[
! apk info -e chromium-tamlinux >/dev/null || exit 0
recipe=$1
work=$(mktemp -d /var/tmp/tam-chromium.XXXXXX)
key=
finish() {
    [ -z "$key" ] || rm -f "/etc/apk/keys/$key"
    deluser tampack >/dev/null 2>&1 || true
    apk del -q .tam-repack || true
    rm -rf "$work"
}
trap finish EXIT
apk add -q --virtual .tam-repack abuild fakeroot tar
mkdir "$work/home" "$work/build"
apk fetch -q -o "$work" chromium
adduser -D -H -h "$work/home" -G abuild tampack
chown -R tampack "$work"
chmod 755 "$work"
su tampack -c "HOME='$work/home' abuild-keygen -a -n -q"
public=$(find "$work/home" -name '*.rsa.pub' | head -n 1)
[ -n "$public" ] || { echo "tam-bud: no signing key was made" >&2; exit 1; }
key=${public##*/}
cp "$public" /etc/apk/keys/
su tampack -c "cd '$work/build' && HOME='$work/home' REPODEST='$work/repo' lua5.5 '$recipe' '$work'/chromium-[0-9]*.apk"
apk add -q chromium-common "$work"/repo/*/x86_64/chromium-tamlinux-[0-9]*.apk
]=]

-- What Grow cannot fetch by itself: Lua 5.5 and the browser without GTK.
function M.grow_packages(ctx)
    local recipe = ctx.cultivar .. "/packaging/alpine/chromium.lua"
    assert(os.execute("test -f " .. quote(recipe)),
        "this Tamlinux version has no browser recipe for Alpine; choose a newer one with --ref")
    ctx.run("apk add lua5.5 lua5.5-dev linux-headers")
    ctx.run("sh -ec " .. quote(M.chromium) .. " tam-chromium " .. quote(recipe))
end

-- Change what starts next time, and leave the running network alone.
function M.desktop_services(ctx)
    local gentoo = require("tam_rootstock.gentoo")
    ctx.run("rc-update add dbus default && rc-update add elogind default")
    -- plugdev may save networks; video may set the screen's brightness.
    ctx.run("adduser " .. ctx.user .. " plugdev && adduser " .. ctx.user .. " video")
    ctx.run("mkdir -p /etc/profile.d")
    ctx.write(gentoo.graphics_file, gentoo.graphics)
    local pipe = assert(io.popen("ls /etc/runlevels/boot /etc/runlevels/default"))
    local names = "\n" .. pipe:read("a") .. "\n"
    pipe:close()
    if names:find("\nnetworkmanager\n", 1, true) then return end
    if names:find("\nnetworking\n", 1, true) or names:find("\nwpa_supplicant\n", 1, true) then
        print("This system has its own network services, so NetworkManager stays off."
            .. " See: tam grow help alpine")
        return
    end
    if names:find("\ndhcpcd\n", 1, true) then ctx.run("rc-update del dhcpcd default") end
    ctx.run("rc-update add networkmanager default")
end

return M
