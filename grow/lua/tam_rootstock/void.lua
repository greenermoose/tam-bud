-- Void Linux with XBPS and runit: musl, the 6.18 kernel and Limine.
-- XBPS builds the new system from an empty folder; there is no stage to unpack.
local quote = require("tam_rootstock.drive").quote
local source = require("tam_rootstock.source")
local M = {}

M.title = "Void Linux"
M.official = "https://repo-default.voidlinux.org"
M.tools = { "xz" }
-- The same Limine release as the other rootstocks, so that they compare fairly.
-- A Void mirror keeps every file below current/.
M.limine = {}
for key, value in pairs(require("tam_rootstock.gentoo").limine) do M.limine[key] = value end
M.limine.path = "current/" .. M.limine.path
M.admin_group = "wheel"
-- pack puts limine-menu.sh here. The kernel hooks below call it.
M.kernel_hook = "/usr/lib/tam-bud/limine-menu"
M.hooks = { "/etc/kernel.d/post-install/95-tam-limine", "/etc/kernel.d/post-remove/95-tam-limine" }
M.cmdline = "rootfstype=btrfs"
-- What dracut needs to ask for the passphrase of an encrypted drive.
M.unlock = "rd.luks.uuid=%s"

-- What Grow and the builder need before Grow adds Tamlinux's own packages.
-- base-system would bring GRUB.
M.base = {
    "base-minimal", "linux6.18", "dracut", "intel-ucode",
    "linux-firmware", "linux-firmware-amd", "linux-firmware-broadcom",
    "linux-firmware-intel", "linux-firmware-network", "linux-firmware-nvidia",
    "btrfs-progs", "cryptsetup", "dosfstools", "zstd", "openssh", "curl", "git", "dhcpcd", "eudev",
    "wireless-regdb", "b43-fwcutter", "bash", "binutils", "gcc", "make", "patch", "xz",
    "lua55", "lua55-devel", "procps-ng",
    "iputils",
}

-- Firmware for hardware Arch does not install by default. Void keeps it in one
-- package with Wi-Fi firmware that is needed, so leave out the folders. XBPS
-- reads this again at each update.
M.noextract = ""
for _, folder in ipairs({ "mellanox", "mrvl", "qed", "qcom", "netronome", "liquidio" }) do
    M.noextract = M.noextract .. "noextract=/usr/lib/firmware/" .. folder .. "/*\n"
end

M.dracut = 'hostonly="no"\nadd_dracutmodules+=" crypt "\nadd_drivers+=" btrfs usb-storage uas sd_mod ahci xhci_pci ehci_pci usbhid "\n'

-- dracut only warns when it leaves a part out.
M.unlock_check = "for i in /boot/initramfs-[0-9]*.img; do lsinitrd $i | grep -q bin/cryptsetup || exit 1; done"

-- The Wi-Fi firmware for the Broadcom BCM4322, which no package may carry.
M.b43 = require("tam_rootstock.alpine").b43

-- XBPS runs this after it installs or removes a kernel. The menu lists the
-- kernels that are there, so it needs no version; during a build there is no
-- menu yet.
M.hook = [=[
#!/bin/sh
# Added by tam-bud.
set -eu
[ -e "${TAM_SETTINGS:-/etc/tam-bud-boot}" ] || [ -e "${TAM_CONF:-/boot/limine.conf}" ] || exit 0
exec "${TAM_MENU:-/usr/lib/tam-bud/limine-menu}"
]=]

local function repositories(url)
    return url("current/musl"), url("current/musl/nonfree")
end

-- A mirror used for the build is not where this system updates from.
M.server_file = "/etc/xbps.d/00-repository-main.conf"
function M.server(base)
    local main, nonfree = repositories(function(path) return base:gsub("/+$", "") .. "/" .. path end)
    return "repository=" .. main .. "\nrepository=" .. nonfree .. "\n"
end

-- The first of these that is there is the one XBPS reads.
M.server_files = { M.server_file, "/usr/share/xbps.d/00-repository-main.conf" }

-- The same for a mirror that the running system, musl or glibc, installs from.
function M.mirror(base, musl)
    -- XBPS checks signatures only for a repository fetched over HTTP.
    assert(base:match("^https?://"),
        "Void does not check package signatures in a folder. Serve it over HTTP and set TAM_SOURCE to its address,"
        .. " or remove the USB drive to use this system's own mirror")
    if musl == nil then musl = os.execute("test -e /lib/ld-musl-x86_64.so.1") == true end
    local text = M.server(base)
    return musl and text or (text:gsub("/current/musl", "/current"))
end

local enabled_in = "/etc/runit/runsvdir/default/"
local function enable(name) return "ln -sfn /etc/sv/" .. name .. " " .. enabled_in end

function M.place(ctx)
    local run, get, target = ctx.run, ctx.source, ctx.target
    local work = target .. "/var/tmp/tam-bud"
    run(("mkdir -p %s %s/var/db/xbps/keys %s/etc/xbps.d %s/etc/dracut.conf.d"):format(work, target, target, target))
    run("cp /var/db/xbps/keys/*.plist " .. target .. "/var/db/xbps/keys/")
    ctx.write("/etc/xbps.d/10-tam-firmware.conf", M.noextract)
    ctx.write("/etc/dracut.conf.d/tam-bud.conf", M.dracut)

    ctx.step("Install Void Linux with its kernel and firmware")
    ctx.enter()
    -- XBPS checks signatures only for a repository fetched over HTTP.
    local main, nonfree = repositories(get.url)
    run(("XBPS_ARCH=x86_64-musl xbps-install -i -r %s -R %s -R %s -Sy %s")
        :format(target, quote(main), quote(nonfree), table.concat(M.base, " ")))
    local inside_main, inside_nonfree = repositories(ctx.inside_url)
    ctx.write(M.server_file, "repository=" .. inside_main .. "\nrepository=" .. inside_nonfree .. "\n")
    -- The downloads would double what the build needs; the scrub drops them anyway.
    run("rm -rf " .. target .. "/var/cache/xbps/*")
    -- The menu lists kernels by version; without these no restore could start.
    run("ls " .. target .. "/boot/vmlinuz-[0-9]* " .. target .. "/boot/initramfs-[0-9]*.img")
    ctx.chroot(M.unlock_check)

    ctx.step("Keep the Limine menu's kernel list up to date")
    for _, path in ipairs(M.hooks) do
        run("mkdir -p " .. target .. path:match("^(.*)/"))
        ctx.write(path, M.hook)
        run("chmod 755 " .. target .. path)
    end

    ctx.step("Add the Wi-Fi firmware for the BCM4322")
    local archive = work .. "/b43.tar.bz2"
    if get.official then
        run("curl -fL --retry 3 -sS -o " .. quote(archive) .. " " .. M.b43.url)
    else
        get.get("current/distfiles/" .. M.b43.name .. ".tar.bz2", archive)
    end
    source.check("sha256", archive, M.b43.sha256)
    run(("tar xjf %s -C %s"):format(archive, work))
    ctx.chroot(("b43-fwcutter -w /usr/lib/firmware /var/tmp/tam-bud/%s.wl_apsta.o >/dev/null"):format(M.b43.name))
    run("rm -rf " .. work)

    -- A computer without a set-up network would start with none.
    ctx.chroot("mkdir -p " .. enabled_in)
    for _, name in ipairs({ "udevd", "dhcpcd", "sshd" }) do ctx.chroot(enable(name)) end
    ctx.write("/etc/hostname", ctx.hostname .. "\n")
end

-- Run the tamlinux checkout's recipe in an empty folder, then install what it
-- made. Arguments: recipe, the package to install, then the signed inputs.
M.repack = [=[
recipe=$1 name=$2
shift 2
work=$(mktemp -d /var/tmp/tam-repack.XXXXXX)
trap 'rm -rf "$work"' EXIT
mkdir "$work/build" "$work/repo"
if [ $# -gt 0 ]; then
    xbps-install -y -D "$@"
    inputs=
    for wanted; do
        inputs="$inputs $(ls /var/cache/xbps/"$wanted"-[0-9]*.xbps)"
    done
else
    inputs=
fi
( cd "$work/build" && lua5.5 "$recipe" $inputs && cp "$name"-[0-9]*.xbps "$work/repo/" )
xbps-rindex -a "$work"/repo/*.xbps
xbps-install -y --repository="$work/repo" "$name"
]=]

-- What Grow cannot fetch by itself: IBus without GTK, and the add-on that
-- keeps Chromium's graphics sandbox working on musl.
function M.grow_packages(ctx)
    local folder = ctx.cultivar .. "/packaging/void/"
    for _, name in ipairs({ "ibus.lua", "chromium-pwrite.lua" }) do
        assert(os.execute("test -f " .. quote(folder .. name)),
            "this Tamlinux version has no " .. name .. " for Void; choose a newer one with --ref")
    end
    local function repack(recipe, name, inputs)
        ctx.run("sh -ec " .. quote(M.repack) .. " tam-repack " .. quote(folder .. recipe) .. " " .. name
            .. (inputs and " " .. inputs or ""))
    end
    -- -S: the package list may be missing, or older than the site's packages.
    ctx.run("xbps-install -Sy lua55 lua55-devel openssl gcc chromium")
    repack("ibus.lua", "ibus-tamlinux", "ibus ibus-hangul")
    repack("chromium-pwrite.lua", "chromium-tamlinux-pwrite")
end

-- The commands that set up a desktop's services, and whether this system's
-- own network services were kept. enabled names the services that are on.
function M.service_commands(enabled)
    local commands = {}
    for _, name in ipairs({ "dbus", "elogind", "polkitd" }) do commands[#commands + 1] = enable(name) end
    -- chronyd sets the clock from the network, unless another service does.
    -- Tamlinux 0.8.11 and older do not install it.
    if not (enabled.ntpd or enabled.openntpd or enabled["isc-ntpd"]) then
        commands[#commands + 1] = "test ! -d /etc/sv/chronyd || " .. enable("chronyd")
    end
    if enabled.NetworkManager then return commands, false end
    if enabled.wpa_supplicant then return commands, true end
    if enabled.dhcpcd then commands[#commands + 1] = "rm -f " .. enabled_in .. "dhcpcd" end
    commands[#commands + 1] = enable("NetworkManager")
    return commands, false
end

-- Change what starts next time, and leave the running network alone.
function M.desktop_services(ctx)
    local gentoo = require("tam_rootstock.gentoo")
    local enabled = {}
    local pipe = assert(io.popen("ls " .. enabled_in))
    for name in pipe:lines() do enabled[name] = true end
    pipe:close()
    local commands, kept = M.service_commands(enabled)
    for _, command in ipairs(commands) do ctx.run(command) end
    -- video may set the screen's brightness; network may save networks.
    ctx.run("usermod -aG video,network " .. ctx.user)
    ctx.run("mkdir -p /etc/profile.d")
    ctx.write(gentoo.graphics_file, gentoo.graphics)
    if kept then
        print("This system has its own network services, so NetworkManager stays off."
            .. " See: tam grow help void")
    end
end

-- How pack treats a restored or packed Void image; see pack.systems.
M.system = {
    scrub = "rm -rf /var/cache/xbps/*\n",
    groups = "video,network",
    -- runit turns swap on after it mounts, so it needs no change.
    keys = "dbus-uuidgen --ensure=/etc/machine-id && mkdir -p /var/lib/dbus"
        .. " && cp /etc/machine-id /var/lib/dbus/machine-id && ssh-keygen -q -A",
}

return M
