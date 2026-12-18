# B9 — The nouveau atomic warning is skipped without root

- **Status:** Fixed on `dev` (live hardware verification on `macprolg` pending)
- **Severity:** medium
- **Affected versions:** command 0.87.0 to 0.90.2
- **Fixed in:** command 0.90.3
- **Reported:** 2026-12-16, during the Tamlinux 0.8.5 Mac checks
- **Found by:** Running the checks as an ordinary user on a MacBookPro11,3
  and a MacBook5,1

Fred agreed on 2026-12-16 that this can be fixed after 0.8.5.

## What happens

`tam look` and `tam grow preflight` should warn when `nouveau` has atomic
modesetting off, because `tam-pane` cannot start then. Run as an ordinary
user, they say nothing.

## What should happen

Warn when the setting is off. When it cannot be determined, say so and give
the remedy instead of staying silent.

## Steps to reproduce

On a computer using `nouveau` with atomic modesetting off, run `tam look`
as an ordinary user, then as root. Only root sees the warning.

## Cause

`/sys/module/nouveau/parameters/atomic` is readable only by root (mode
0400). `src/look_hw.c` and `grow/lua/tam_grow/preflight.lua` treat the failed
read as nothing to report.

## Fix and verification

Fixed in command 0.90.3 on `dev`. When `/sys/module/nouveau/parameters/atomic`
cannot be read without root, `src/look_hw.c`, `src/install.c` (`graphics_setup`),
and `grow/lua/tam_grow/preflight.lua` detect `nouveau` from DRM/sysfs and check
`/proc/cmdline` (`nouveau.atomic=`) and `/etc/modprobe.d` +
`/usr/lib/modprobe.d` (`options nouveau ... atomic=`), with `/proc/cmdline`
taking precedence over `modprobe.d` and `/etc/modprobe.d` shadowing
`/usr/lib/modprobe.d` by filename. Warnings explain that the live parameter is
unreadable without root, distinguish requested configuration from the loaded
driver (noting that `modprobe.d` does not take effect if `nouveau` loads in
initramfs), and give the remedy. Verified with unreadable-file (`chmod 000`)
fixture tests in `tests/test_look.c`, `tests/run.lua`, and
`tests/grow/test_preflight.lua`. Live confirmation on `macprolg` belongs to
Tamlinux 0.8.7 fleet verification.
