# B9 — The nouveau atomic warning is skipped without root

- **Status:** Confirmed
- **Severity:** medium
- **Affected versions:** command 0.87.0 to 0.88.2
- **Fixed in:** Open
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

Open. When the read is refused, look for `nouveau.atomic=` in `/proc/cmdline`
and `options nouveau atomic=` in `/etc/modprobe.d` and
`/usr/lib/modprobe.d`. Those files show what was requested, not what the
loaded driver uses: a default missing from the initramfs does not take
effect. Word the result accordingly. Add fixture tests for both programs.
