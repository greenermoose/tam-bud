-- Smallest Gentoo that boots to a login prompt: the plain glibc OpenRC
-- stage3, an official prebuilt kernel, and the tools to fetch tam-bud.
-- The stage3 brings the compiler and C library.
local quote = require("tam_rootstock.drive").quote
local source = require("tam_rootstock.source")
local M = {}

M.title = "Gentoo Linux"
M.official = "https://distfiles.gentoo.org"
M.tools = { "gpg", "xz" }
M.keys = "/usr/share/openpgp-keys/gentoo-release.asc"
-- Building Limine needs LLVM, Clang and LLD, so use its own release.
M.limine = {
    url = "https://github.com/Limine-Bootloader/Limine/releases/download/v12.12.0/limine-binary.tar.xz",
    sha256 = "112c67884dcd7c9d3c2305fa039776915ac1bd7d3eb971cb3e744ebb9218ad30",
    path = "limine/limine-binary-12.12.0.tar.xz",
}

function M.stage3_path(signed)
    local path = source.signed_text(signed):match("(%d+T%d+Z/stage3%-amd64%-openrc%-%d+T%d+Z%.tar%.xz) %d+")
    return "releases/amd64/autobuilds/" .. assert(path, "the stage3 list names no plain OpenRC stage3")
end

-- Snapshots in the signed list, newest first: { name=, sha512= }.
function M.snapshots(signed)
    local found = {}
    for sum, name in source.signed_text(signed):gmatch("(%x+)  (gentoo%-%d%d%d%d%d%d%d%d%.xz%.sqfs)") do
        if #sum == 128 then found[#found + 1] = { name = name, sha512 = sum } end
    end
    table.sort(found, function(a, b) return a.name > b.name end)
    return found
end

-- The official prebuilt kernel that gentoo-kernel-bin would unpack. Only the
-- kernel and its modules are used: that ebuild also unpacks the whole kernel
-- source, which takes most of an hour on a USB 2.0 stick.
function M.kernel_package(manifest, version)
    for line in manifest:gmatch("[^\n]+") do
        local name, sum = line:match("^DIST (gentoo%-kernel%-%S+%.amd64%.gpkg%.tar) %d+ .-SHA512 (%x+)")
        local build = name and name:match("^gentoo%-kernel%-" .. version:gsub("%p", "%%%0") .. "%-(%d+)%.amd64")
        if build then
            return {
                name = name, sha512 = sum, build = build,
                path = ("pub/proj/dist-kernel/binpkg/amd64/%s/%s"):format(version:match("^%d+%.%d+"), name),
            }
        end
    end
    error("no prebuilt kernel " .. version .. " in the package tree", 0)
end

local portage = [[

# Added by tam-bud.
FEATURES="getbinpkg"
INSTALL_MASK="/usr/share/doc /usr/share/info /usr/share/gtk-doc"
]]

-- Portage normally writes everything to the drive after each package. On a
-- USB stick that took over a minute each time. This adds to FEATURES in
-- make.conf and lasts for one command; grow writes everything out at the end.
M.environment = "FEATURES=-merge-sync "

-- What to put in front of emerge so that it uses a mirror or USB folder.
-- Keep the USE defaults of the desktop profile: the official prebuilt
-- packages match only those, and Portage compiles whatever does not match.
local function from(base)
    if not base then return M.environment end
    local words = source.portage_from(base .. "/releases/amd64/binpackages/23.0/x86-64")
    for index, word in ipairs(words) do words[index] = quote(word) end
    return M.environment .. ("GENTOO_MIRRORS='%s https://distfiles.gentoo.org' %s "):format(
        source.portage_mirror(base), table.concat(words, " "))
end

-- Checking signatures needs no agent. An agent keeps running with its home on
-- the new drive, and a drive in use cannot be prepared again.
local gpg = "gpg --batch --quiet --no-autostart"

local function verify(gnupg, files, run)
    run(("GNUPGHOME=%s " .. gpg .. " --trust-model always --verify %s"):format(quote(gnupg), files))
end

-- Both name the plain OpenRC stage3. Gentoo's site now and then serves a list
-- from just before it was signed; the other one is then still signed.
M.stage3_lists = { "latest-stage3-amd64-openrc.txt", "latest-stage3.txt" }

function M.signed_list(get, work, run)
    for index, name in ipairs(M.stage3_lists) do
        local path = "releases/amd64/autobuilds/" .. name
        if index > 1 and not get.exists(path) then break end
        local list = get.get(path, work .. "/stage3.txt")
        if pcall(verify, work .. "/gnupg", list, run) then return list end
    end
    error("Gentoo's stage3 list has no valid signature at " .. tostring(get.base)
        .. ". On Gentoo's own site this usually passes within an hour. Try again later.", 0)
end

function M.place(ctx)
    local run, get, target = ctx.run, ctx.source, ctx.target
    local work = target .. "/var/tmp/tam-bud"
    run("mkdir -p " .. work .. "/gnupg && chmod 700 " .. work .. "/gnupg")
    run(("GNUPGHOME=%s/gnupg " .. gpg .. " --import %s"):format(work, M.keys))

    ctx.step("Get the plain OpenRC stage3, with its compiler and C library")
    local path = M.stage3_path(source.read(M.signed_list(get, work, run)))
    get.get(path .. ".asc", work .. "/stage3.asc")
    get.get(path, work .. "/stage3.tar.xz")
    verify(work .. "/gnupg", work .. "/stage3.asc " .. work .. "/stage3.tar.xz", run)

    ctx.step("Unpack the stage3")
    run(("tar xpf %s/stage3.tar.xz -C %s --xattrs-include='*.*' --numeric-owner --exclude='./dev/*'"
        .. " --exclude='./usr/share/doc/*' --exclude='./usr/share/info/*' --exclude='./usr/share/gtk-doc/*'")
        :format(work, target))
    run("rm " .. work .. "/stage3.tar.xz")

    ctx.step("Get the package tree")
    local sums = get.get("snapshots/squashfs/sha512sum.txt", work .. "/snapshots.txt")
    verify(work .. "/gnupg", sums, run)
    local tree
    for index, item in ipairs(M.snapshots(source.read(sums))) do
        if index > 30 then break end
        if get.exists("snapshots/squashfs/" .. item.name) then tree = item; break end
    end
    assert(tree, "no recent package tree at " .. get.base)
    local images = target .. "/var/db/repos/images"
    run(("mkdir -p %s %s/var/db/repos/gentoo"):format(images, target))
    get.get("snapshots/squashfs/" .. tree.name, images .. "/gentoo.sqfs")
    source.check("sha512", images .. "/gentoo.sqfs", tree.sha512)
    ctx.fstab("/var/db/repos/images/gentoo.sqfs /var/db/repos/gentoo squashfs ro,loop 0 0")

    local etc = target .. "/etc/portage"
    run(("mkdir -p %s/repos.conf %s/package.use %s/etc/dracut.conf.d"):format(etc, etc, target))
    ctx.write("/etc/portage/repos.conf/gentoo.conf",
        "[DEFAULT]\nmain-repo = gentoo\n\n[gentoo]\nlocation = /var/db/repos/gentoo\nauto-sync = no\n")
    ctx.write("/etc/portage/package.use/tam-bud", "sys-kernel/installkernel dracut\n")
    ctx.append("/etc/portage/make.conf", portage)
    -- Work on any computer, not only the one doing the install.
    ctx.write("/etc/dracut.conf.d/tam-bud.conf", 'hostonly="no"\n'
        .. 'add_drivers+=" usb_storage uas xhci_pci ehci_pci ohci_pci sd_mod nvme ahci hid_apple usbhid ext4 "\n')
    if ctx.image then M.image_settings(ctx) end

    ctx.enter()
    ctx.chroot("mount /var/db/repos/gentoo")
    -- Match the packages Tamlinux will add later.
    ctx.chroot("eselect profile set default/linux/amd64/23.0/desktop")

    if not get.official then ctx.share_source() end
    local settings = from(not get.official and ctx.inside_url(""):match("^(.-)/*$"))
    ctx.step("Install the boot and network tools")
    ctx.chroot("getuto")
    ctx.chroot(settings .. "emerge --color=n --quiet --noreplace --getbinpkg --binpkg-changed-deps=n"
        .. " --with-bdeps=n sys-kernel/installkernel sys-kernel/dracut net-misc/dhcpcd sys-fs/dosfstools dev-vcs/git"
        .. (ctx.image and " " .. M.image_packages or ""))

    ctx.step("Install the kernel")
    local best = ctx.capture("portageq best_visible / ebuild sys-kernel/gentoo-kernel-bin")
    local version = assert(best:match("gentoo%-kernel%-bin%-([%d.]+)"), "no stable kernel in the package tree")
    local kernel = M.kernel_package(
        source.read(target .. "/var/db/repos/gentoo/sys-kernel/gentoo-kernel-bin/Manifest"), version)
    local file = get.get(kernel.path, work .. "/kernel.tar")
    source.check("sha512", file, kernel.sha512)
    run(("mkdir %s/kernel && tar xOf %s --wildcards '*/image.tar.xz' | tar xJf - -C %s/kernel --wildcards"
        .. " 'image/lib/modules' 'image/usr/src/linux-*/arch/x86/boot/uki.efi'"):format(work, file, work))
    ctx.chroot([=[
cd /var/tmp/tam-bud/kernel/image
release=$(ls lib/modules)
rm -f lib/modules/$release/build lib/modules/$release/source lib/modules/$release/vmlinuz
mkdir -p /usr/lib/modules
mv lib/modules/$release /usr/lib/modules/
# The package keeps the kernel inside its unified image; bzImage is empty.
objcopy usr/src/linux-$release/arch/x86/boot/uki.efi ../spare.efi --dump-section .linux=/boot/vmlinuz-$release
depmod $release
dracut --quiet --force /boot/initramfs-$release.img $release
]=])
    if ctx.image then ctx.chroot(require("tam_rootstock.void").unlock_check) end
    -- Portage takes over the kernel at the next system update.
    ctx.append("/var/lib/portage/world", "sys-kernel/gentoo-kernel-bin\n")
    run("rm -rf " .. target .. "/var/cache/binhost/* " .. target .. "/var/cache/distfiles/* " .. work)

    ctx.chroot("rc-update add dhcpcd default && rc-update add sshd default")
    ctx.write("/etc/conf.d/hostname", 'hostname="' .. ctx.hostname .. '"\n')
end

-- An image goes to computers that are not this one: it carries their firmware,
-- and the tools for the Btrfs file system the four systems share.
-- cryptsetup opens an encrypted drive.
M.image_packages = "sys-fs/btrfs-progs sys-fs/cryptsetup sys-kernel/linux-firmware net-wireless/wireless-regdb"
    .. " net-wireless/b43-fwcutter =sys-firmware/b43-firmware-6.30.163.46"

-- Firmware for hardware Arch does not install by default: Snapdragon boards,
-- data center network cards and switches, Marvell and old QLogic parts. About
-- 930 MiB. amd-ucode stays, though Arch ships it apart: on Gentoo this package
-- is where AMD microcode comes from.
M.firmware_dropped = {
    "qcom", "mellanox", "netronome", "liquidio", "qed", "mrvl", "libertas", "mwl8k",
    "mwlwifi", "qlogic", "ql2*_fw.bin",
    -- Links to Qualcomm files, which would be left pointing at nothing.
    "a300_pfp.fw", "a300_pm4.fw",
}

-- Portage skips these paths when it installs or updates linux-firmware. The
-- ebuild installs below /lib; /usr/lib is named in case that changes.
function M.firmware_env()
    local masks = { "/usr/share/doc", "/usr/share/info", "/usr/share/gtk-doc" }
    for _, name in ipairs(M.firmware_dropped) do
        masks[#masks + 1] = "/lib/firmware/" .. name
        masks[#masks + 1] = "/usr/lib/firmware/" .. name
    end
    return 'INSTALL_MASK="' .. table.concat(masks, " ") .. '"\n'
end

function M.image_settings(ctx)
    ctx.run("mkdir -p " .. ctx.target .. "/etc/portage/package.license "
        .. ctx.target .. "/etc/portage/package.accept_keywords "
        .. ctx.target .. "/etc/portage/package.env " .. ctx.target .. "/etc/portage/env")
    ctx.write("/etc/portage/env/tam-bud-firmware", M.firmware_env())
    ctx.write("/etc/portage/package.env/tam-bud-image", "sys-kernel/linux-firmware tam-bud-firmware\n")
    -- With udev, Portage would build btrfs-progs and its documentation tools.
    ctx.write("/etc/portage/package.use/tam-bud-image", "sys-fs/btrfs-progs -udev\n")
    ctx.write("/etc/portage/package.license/tam-bud-image",
        "sys-firmware/b43-firmware Broadcom\nsys-kernel/linux-firmware linux-fw-redistributable no-source-code\n")
    ctx.write("/etc/portage/package.accept_keywords/tam-bud-image", "sys-firmware/b43-firmware **\n")
    ctx.write("/etc/dracut.conf.d/tam-bud-image.conf", 'add_dracutmodules+=" btrfs crypt "\nadd_drivers+=" btrfs "\n')
end

-- The desktop profile's defaults bring GTK through polkit's agent and libpulse,
-- and Qt through wpa_supplicant's window. Tamlinux has its own of each, and its
-- browser runs without either toolkit.
M.package_use = "media-video/pipewire sound-server pipewire-alsa\n"
    .. "sys-auth/polkit -gtk\nmedia-libs/libpulse -gtk\nnet-wireless/wpa_supplicant -gui\n"
    -- tam-taos reads PDFs through poppler-glib, which needs the cairo flag.
    .. "app-text/poppler cairo -qt5 -qt6\n"
    -- mbsync signs in to Gmail with a token through Cyrus SASL.
    .. "net-mail/isync sasl\n"

-- Gentoo's Noto holds every weight and width, 445 MiB. Keep regular, bold and
-- italic of every script, as Void does: 55 MiB. Portage applies this to its
-- own signed package, so nothing is built from source.
M.package_env = "media-fonts/noto tamlinux-noto\n"
M.noto_env = 'INSTALL_MASK="${INSTALL_MASK}'
for _, part in ipairs({ "Condensed", "-Thin", "-ExtraLight", "-Light", "-Medium", "-SemiBold", "-ExtraBold", "-Black" }) do
    M.noto_env = M.noto_env .. " /usr/share/fonts/noto/*" .. part .. "*"
end
M.noto_env = M.noto_env .. '"\n'

-- Packages the guided install cannot fetch by itself: Lua 5.5 and the recipes
-- Gentoo lacks. ctx.cultivar is root's copy of the tamlinux repository.
function M.grow_packages(ctx)
    local overlay = ctx.cultivar .. "/packaging/gentoo"
    assert(os.execute("test -f " .. overlay .. "/profiles/repo_name"),
        "this Tamlinux version does not support Gentoo; choose a newer one with --ref")
    ctx.run("mkdir -p /etc/portage/repos.conf /etc/portage/package.use /etc/portage/package.env /etc/portage/env")
    ctx.write("/etc/portage/repos.conf/tamlinux.conf",
        "[tamlinux]\nlocation = " .. overlay .. "\nauto-sync = no\n")
    ctx.write("/etc/portage/package.use/tamlinux", M.package_use)
    ctx.write("/etc/portage/env/tamlinux-noto", M.noto_env)
    ctx.write("/etc/portage/package.env/tamlinux", M.package_env)
    -- xdg-desktop-portal is compiled with glib-utils but its recipe forgets it.
    local emerge = from(not ctx.source.official and ctx.source.url(""):match("^(.-)/*$"))
        .. "emerge --color=n --quiet --getbinpkg --autounmask=n "
    -- The icon theme accepts librsvg or GTK 4. With librsvg already there,
    -- Portage does not choose GTK.
    ctx.run(emerge .. "--noreplace dev-lang/tamlinux-lua dev-util/glib-utils gnome-base/librsvg")
    -- The plain stage3 builds these without elogind, so a console login would
    -- not count as a session and tam-desktop could not start. Gentoo's own
    -- isync lacks sasl, and an earlier Tamlinux may have installed that one:
    -- this compiles it once, and Cyrus SASL comes as a signed package.
    ctx.run(emerge .. "--oneshot --newuse --binpkg-respect-use=y"
        .. " sys-auth/pambase sys-libs/pam sys-apps/util-linux sys-process/procps net-mail/isync")
end

-- Read at each login, so a USB drive draws at full speed on other computers.
-- Mesa's driver for the GeForce 9400M faults and leaves the desktop blank.
M.graphics_file = "/etc/profile.d/tam-bud-graphics.sh"
M.graphics = [=[
# Added by tam-bud. When a GeForce 9400M is the only graphics card, let the
# processor draw: the card's OpenGL driver leaves the desktop blank.
# To turn this off, empty this file.
tam_old=
for tam_card in /sys/class/drm/card[0-9] /sys/class/drm/card[0-9][0-9]; do
    [ -r "$tam_card/device/vendor" ] || continue
    case "$(cat "$tam_card/device/vendor"):$(cat "$tam_card/device/device" 2>/dev/null)" in
        0x10de:0x0861|0x10de:0x0863) tam_old=yes ;;
        *) tam_old=; break ;;
    esac
done
if [ -n "$tam_old" ]; then
    export MESA_LOADER_DRIVER_OVERRIDE="${MESA_LOADER_DRIVER_OVERRIDE:-kms_swrast}"
    export LIBGL_ALWAYS_SOFTWARE="${LIBGL_ALWAYS_SOFTWARE:-1}"
    export GALLIUM_DRIVER="${GALLIUM_DRIVER:-llvmpipe}"
fi
unset tam_old tam_card
]=]

-- Change what starts next time, and leave the running network alone.
function M.desktop_services(ctx)
    ctx.run("rc-update add dbus default && rc-update add elogind default")
    -- plugdev may save networks; video may set the screen's brightness.
    ctx.run("usermod -aG plugdev,video " .. ctx.user)
    ctx.write(M.graphics_file, M.graphics)
    local pipe = assert(io.popen("ls /etc/runlevels/boot /etc/runlevels/default"))
    local names = "\n" .. pipe:read("a") .. "\n"
    pipe:close()
    -- chronyd sets the clock from the network, unless another service does.
    -- Tamlinux 0.8.11 and older do not install it.
    if not (names:find("\nntpd\n", 1, true) or names:find("\nntp-client\n", 1, true)) then
        ctx.run("test ! -e /etc/init.d/chronyd || rc-update add chronyd default")
    end
    if names:find("\nNetworkManager\n", 1, true) then return end
    if names:find("\nwpa_supplicant\n", 1, true) or names:gsub("\nnet%.lo\n", "\n"):find("\nnet%.") then
        print("This system has its own network services, so NetworkManager stays off."
            .. " See: tam grow help gentoo")
        return
    end
    if names:find("\ndhcpcd\n", 1, true) then ctx.run("rc-update del dhcpcd default") end
    ctx.run("rc-update add NetworkManager default")
end

M.admin_group = "wheel"
-- What dracut needs to ask for the passphrase of an encrypted drive.
M.unlock = "rd.luks.uuid=%s"
-- Gentoo's installkernel runs this after it puts a kernel in /boot.
M.kernel_hook = "/etc/kernel/postinst.d/95-tam-limine.install"

return M
