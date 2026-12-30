#!/bin/sh
# First step on a bare or live Linux system. Needs only a POSIX shell.
#
#   sh grow/start.sh                 look around and report; change nothing
#   sh grow/start.sh drives          list drives that could hold Tamlinux
#   sh grow/start.sh prepare ...     prepare a drive (see: prepare --help)
#   sh grow/start.sh grow ...        grow Tamlinux on this installed system
#   sh grow/start.sh image ...       plan, build or restore an image (see: image --help)
#
# It works out which Linux is running, finds a USB drive or a network to get
# files from, gets Lua if it is missing, and hands over to grow/drive.lua.
#
# Settings: TAM_SOURCE=DIR or URL   use this source; skip the search
#           TAM_PROBE_ROOT=DIR      read system files below DIR (tests)
#
# /etc/tamlinux/mirrors, if it is there, says where tam-image-update gets its
# files (files=URL) and Git repositories (git=URL). TAM_SOURCE and --git-base
# win over it; TAM_MIRRORS=off ignores it.
set -eu
# The new system's files must be readable by its own users and tools.
umask 022

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
probe=${TAM_PROBE_ROOT:-}
usb_mount=/run/tam-source

say() { printf '%s\n' "$*"; }
stop() { printf 'STOP: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

rootstock() {
    id=$(sed -n 's/^ID=//p' "$probe/etc/os-release" 2>/dev/null | tr -d "\"'" | head -n 1)
    case $id in
        arch|alpine|void|gentoo) say "$id" ;;
        # Some Gentoo live images have no ID line.
        *) if [ -e "$probe/etc/gentoo-release" ]; then say gentoo; else say "unknown"; fi ;;
    esac
}

package_site() {
    case $1 in
        arch) say https://geo.mirror.pkgbuild.com/core/os/x86_64/core.db ;;
        alpine) say https://dl-cdn.alpinelinux.org/alpine/latest-stable/main/x86_64/APKINDEX.tar.gz ;;
        void) say https://repo-default.voidlinux.org/current/x86_64-repodata ;;
        gentoo) say https://distfiles.gentoo.org/releases/amd64/autobuilds/latest-stage3-amd64-openrc.txt ;;
    esac
}

# True if the URL answers. Reads headers only.
reachable() {
    if have curl; then curl -fsIL --connect-timeout 8 --max-time 20 "$1" >/dev/null 2>&1
    elif have wget; then wget -q -T 20 --spider "$1" >/dev/null 2>&1
    else return 1; fi
}

# A source folder holds distro/NAME (a copy of that distribution's files) or
# a kit written by "tam grow pack-media".
is_source() { [ -d "$1/distro/$stock" ] || [ -f "$1/media-manifest.json" ]; }

on_usb() {
    case $(readlink -f "$probe/sys/class/block/$1" 2>/dev/null) in
        */usb[0-9]*) return 0 ;;
    esac
    return 1
}

# Look in folders that are already mounted, then on USB partitions that are
# not. Only USB drives are mounted, read-only and without journal replay.
find_usb() {
    for dir in "$probe"/mnt "$probe"/mnt/* "$probe"/media/* "$probe"/run/media/*/* "$probe$usb_mount"; do
        if [ -d "$dir" ] && is_source "$dir"; then say "$dir"; return 0; fi
    done
    [ -r "$probe/proc/partitions" ] && [ "$(id -u)" = 0 ] || return 1
    while read -r _ _ _ name; do
        case $name in ''|name) continue ;; esac
        [ -e "$probe/sys/class/block/$name/partition" ] && on_usb "$name" || continue
        grep -q "^/dev/$name " "$probe/proc/mounts" && continue
        mkdir -p "$probe$usb_mount"
        # The caller reads the folder from standard output, where mount writes
        # some of its warnings.
        mount -t vfat -o ro "/dev/$name" "$probe$usb_mount" >/dev/null 2>&1 ||
            mount -t exfat -o ro "/dev/$name" "$probe$usb_mount" >/dev/null 2>&1 ||
            mount -t ext4 -o ro,noload "/dev/$name" "$probe$usb_mount" >/dev/null 2>&1 || continue
        if is_source "$probe$usb_mount"; then say "$probe$usb_mount"; return 0; fi
        umount "$probe$usb_mount" >/dev/null 2>&1
    done <"$probe/proc/partitions"
    return 1
}

find_lua() {
    for name in lua5.5 lua55 lua5.4 lua54 lua; do
        if have "$name" && "$name" -e 'os.exit(_VERSION >= "Lua 5.4" and 0 or 1)' 2>/dev/null; then
            command -v "$name"; return 0
        fi
    done
    return 1
}

get_lua() {
    [ "$(id -u)" = 0 ] || stop "Lua is missing. Run this as root so it can be installed."
    say "Lua is missing. Getting it with this system's package manager."
    case $stock:$kind in
        arch:usb) pacman -U --noconfirm --needed "$source"/pkg/lua-5*.pkg.tar.zst ;;
        arch:*)
            # -y only when there is no package list, as on a live system:
            # refreshing it on an installed Arch would be a partial upgrade.
            if [ -e /var/lib/pacman/sync/extra.db ]; then pacman -S --noconfirm --needed lua
            else pacman -Sy --noconfirm --needed lua; fi ;;
        gentoo:*)
            have emerge || stop "This Gentoo live system has no Lua."
            # A folder is a plain path to distfiles; Portage cannot fetch file://.
            files=$source/distro/gentoo
            case $kind:$source in
                usb:*) set -- "file://$files" "$files/distfiles" ;;
                network:?*) set -- "$files" "$files" ;;
                *) set -- ;;
            esac
            lua='emerge --quiet --noreplace --getbinpkg dev-lang/lua:5.4'
            if [ $# -gt 0 ]; then
                # Only the chosen source; see portage_only in lua/tam_rootstock/source.lua.
                GENTOO_MIRRORS="$2 https://distfiles.gentoo.org" unshare -m /bin/sh -c 'mkdir -p /etc/portage/binrepos.conf && mount -t tmpfs none /etc/portage/binrepos.conf && printf "[chosen]\nsync-uri = %s\nverify-signature = true\n" "$0" >/etc/portage/binrepos.conf/chosen.conf && exec "$@"' "$1/releases/amd64/binpackages/23.0/x86-64" $lua
            else $lua; fi ;;
        *:usb) stop "Getting Lua from a USB drive works only on Arch so far. Connect a network." ;;
        alpine:*) apk add lua5.5 || apk add lua5.4 ;;
        void:*) xbps-install -Sy lua55 || xbps-install -Sy lua54 ;;
        *) stop "No known way to get Lua on this system." ;;
    esac
}

stock=$(rootstock)
say "Running on: $stock"
[ "$stock" != unknown ] || stop "This is not Arch, Alpine, Void or Gentoo."

mirrors=$probe/etc/tamlinux/mirrors
if [ "${1:-}" = update ] && [ "${TAM_MIRRORS:-}" != off ] && [ -f "$mirrors" ]; then
    say "Mirrors: $mirrors"
    [ -n "${TAM_SOURCE:-}" ] || TAM_SOURCE=$(sed -n 's/^files=//p' "$mirrors" | head -n 1)
    TAM_GIT_BASE=${TAM_GIT_BASE:-$(sed -n 's/^git=//p' "$mirrors" | head -n 1)}
    # A half-written file must not send an update to the internet.
    [ -n "$TAM_SOURCE" ] && [ -n "$TAM_GIT_BASE" ] ||
        stop "$mirrors needs a files= line and a git= line."
    export TAM_GIT_BASE
fi

kind=none
source=
# A plan needs no files, and searching for them can mount a USB drive.
if { [ "${1:-}" = image ] && [ "${2:-}" != build ] && [ "${2:-}" != restore ]; } ||
    { [ "${1:-}" = update ] && { [ "${2:-}" = --undo ] || [ "${2:-}" = --accept ] || [ "${2:-}" = --help ]; }; }; then
    :
elif [ -n "${TAM_SOURCE:-}" ]; then
    source=${TAM_SOURCE%/}
    case $source in
        http://*|https://*) kind=network ;;
        *) is_source "$source" || stop "$source has no distro/$stock folder and no media-manifest.json."
           source=$(CDPATH= cd -- "$source" && pwd)
           kind=usb ;;
    esac
    say "Files from: $source (you chose it)"
elif [ "${1:-}" = update ]; then
    kind=network
    say "Packages from: the sites this system is set to use"
elif source=$(find_usb); then
    kind=usb
    say "Files from: $source (USB drive or folder)"
elif reachable "$(package_site "$stock")"; then
    kind=network
    say "Files from: the network"
else
    say "Files from: nowhere yet. No USB drive with Tamlinux files, and"
    say "  $(package_site "$stock") did not answer."
    say "  Plug in a cable or join Wi-Fi, or insert the USB drive. If the network"
    say "  works but this fails, check the clock with: date"
fi

lua=$(find_lua) || lua=
say "Lua: ${lua:-missing}"

if [ $# -eq 0 ]; then
    for tool in sfdisk mkfs.fat mkfs.ext4 mkswap tar gpg git make cc; do
        have "$tool" && say "$tool: yes" || say "$tool: missing"
    done
    say "Next: sh grow/start.sh drives"
    exit 0
fi

if [ -z "$lua" ]; then
    [ "${1:-}" != update ] || stop "Install Lua before running the update."
    [ "$kind" != none ] || stop "Lua is missing and there is nowhere to get it from."
    get_lua
    lua=$(find_lua) || stop "Lua was installed but does not run."
fi

TAM_STOCK=$stock TAM_SOURCE_KIND=$kind TAM_SOURCE=$source
export TAM_STOCK TAM_SOURCE_KIND TAM_SOURCE
case "${1:-}:${2:-}" in
    update:*|image:replace|image:undo|image:drop-old)
        for flag do
            [ "$flag" = --apply ] || continue
            [ "$(id -u)" = 0 ] || stop "Run this command as root."
            exec 9>/run/tam-bud-shared.lock
            flock -n 9 || stop "Another shared-drive operation is running."
            "$lua" -E "$here/drive.lua" "$@" 9>&-
            exit $?
        done ;;
esac
exec "$lua" -E "$here/drive.lua" "$@"
