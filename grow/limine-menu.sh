#!/bin/sh
# List the installed kernels in the Limine menu, newest first.
#
# tam-bud puts this where the system runs it after installing a kernel. Run
# it by hand after removing one. The system names the kernel it installed;
# if that one cannot start, this says so and fails.
#
# It rewrites only the lines between the two marks in limine.conf. The menu
# title and the kernel settings come from the first entry there, so change
# them in that entry.
set -eu

boot=${TAM_BOOT:-/boot}
modules=${TAM_MODULES:-/lib/modules}
conf=$boot/limine.conf
first_mark='# tam-bud kernels: start'
last_mark='# tam-bud kernels: end'
# Where boot() finds this system's kernels.
prefix=

stop() { printf 'limine-menu: %s\n' "$*" >&2; exit 1; }

# A drive holding several systems: each has its own kernel folder and its own
# pair of marks in one limine.conf.
settings_file=${TAM_SETTINGS:-/etc/tam-bud-boot}
if [ -r "$settings_file" ]; then
    name=$(sed -n 's/^name=\([a-z]*\)$/\1/p' "$settings_file")
    conf=${TAM_CONF:-$(sed -n 's/^conf=//p' "$settings_file")}
    [ -n "$name" ] && [ -n "$conf" ] || stop "$settings_file names no system or menu. Nothing was changed."
    first_mark="# tam-bud kernels $name: start"
    last_mark="# tam-bud kernels $name: end"
    prefix=/$name
fi

[ -f "$conf" ] || stop "$conf is missing. Is the boot partition mounted?"
[ "$(grep -cxF "$first_mark" "$conf")" = 1 ] && [ "$(grep -cxF "$last_mark" "$conf")" = 1 ] ||
    stop "$conf does not have the two tam-bud marks. Nothing was changed."

marked() { sed -n "/^$first_mark\$/,/^$last_mark\$/p" "$conf"; }
title=$(marked | sed -n 's|^/||p' | head -n 1)
settings=$(marked | sed -n 's/^ *cmdline: *//p' | head -n 1)
[ -n "$title" ] && [ -n "$settings" ] || stop "$conf has no title or kernel settings to copy. Nothing was changed."

# A kernel counts if it can start: a real image (Linux on x86 has "HdrS" at
# byte 514), its initramfs, and its modules. An empty placeholder does not.
kernels() {
    for image in "$boot"/vmlinuz-*; do
        version=${image##*/vmlinuz-}
        [ -s "$boot/initramfs-$version.img" ] && [ -d "$modules/$version" ] || continue
        [ "$(dd if="$image" bs=1 skip=514 count=4 2>/dev/null | tr -d '\0')" = HdrS ] || continue
        printf '%s\n' "$version"
    done | sort -rV
}

entry() {
    printf '/%s\n    comment: Linux %s\n    protocol: linux\n' "$1" "$2"
    printf '    path: boot():%s/vmlinuz-%s\n    module_path: boot():%s/initramfs-%s.img\n' "$prefix" "$2" "$prefix" "$2"
    printf '    cmdline: %s\n\n' "$3"
}

found=$(kernels)
[ -n "$found" ] || stop "no kernel in $boot has its initramfs and modules. Nothing was changed."

new=$conf.new
trap 'rm -f "$new"' EXIT
{
    sed "/^$first_mark\$/q" "$conf"
    newest=yes
    for version in $found; do
        if [ -n "$newest" ]; then
            entry "$title" "$version" "$settings"
            entry "$title (basic graphics)" "$version" "$settings nomodeset"
            newest=
        else
            entry "$title, Linux $version" "$version" "$settings"
        fi
    done
    sed -n "/^$last_mark\$/,\$p" "$conf"
} >"$new"
mv "$new" "$conf"
sync
printf 'Limine menu: %s\n' "$(printf '%s' "$found" | tr '\n' ' ')"
[ $# -eq 0 ] || printf '%s\n' "$found" | grep -qxF -- "$1" ||
    stop "Linux $1 is not in the menu: its image, initramfs or modules are missing."
