# Design principles

These are the rules the bud is built around. A change that breaks one of
them needs a decision, not just a commit.

- **No package manager.** The bud runs on a bare Linux rootstock. It
  never calls pacman and needs no package database on the target.
- **Two artifacts only.** Installing the bud puts `/usr/bin/tam` and
  `/usr/share/doc/tamlinux/` on the rootstock, and nothing else. The
  lifecycle test checks that claim file by file.
- **Static link.** `/usr/bin/tam` carries libtam inside it. There are no
  `/usr/lib/libtam*` files and no shared libtam dependency; `make
  check-deps` uses `ldd` to refuse a build that breaks this.
- **Pinned inputs.** `components.lock` names the exact libtam and tam
  commits the build uses. A build is reproducible from those pins and
  the state of the sibling checkouts in `REPOS`.
- **A small, named doc set.** `bud-docs.list` names the slice of
  tam/knowledge that ships with the bud, so the first tam commands work
  before any scion is grown.
- **Reversible.** Growing a scion replaces the bud's two paths with
  symlinks into `/usr/lib/tamlinux/`. `tam uninstall --self` takes the
  rootstock back to bare.
