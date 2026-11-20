# tam-bud

Non-pacman, rootstock-agnostic bootstrap for Tamlinux.

`tam-bud` installs **only two things** onto a bare Linux rootstock:
1. `/usr/bin/tam` — standalone ELF binary with `libtam.a` statically linked (zero `/usr/lib/libtam*` files).
2. `/usr/share/doc/tamlinux/` — the initial bud documentation subset of the Tamlinux knowledge corpus.

From a bare rootstock, `/usr/bin/tam` lets you:
- Read Tamlinux documentation immediately (`tam`, `tam hi`, `tam show`, `tam search`).
- Inspect hardware and rootstock readiness (`tam inspect`).
- Grow, upgrade, roll back, or uninstall a Tamlinux scion under `/usr/lib/tamlinux/` (including `tam uninstall --self` to remove `tam-bud` cleanly back to bare rootstock).
- Launch installed cultivar commands (`tam run <cmd>`, or directly via `/usr/bin/tamlinux/` on `PATH` once grown).

## Building and testing

```sh
make build REPOS=..
make install DESTDIR=/tmp/bare-root
make test REPOS=..
```
