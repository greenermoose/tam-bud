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
- **Pinned inputs.** The bootstrap builds its own command and Volume 0.
  Its lock pins libtam. The full source delivery pairs tam-bud with the
  exact tam-alot revision named in source-build.json.
- **One searchable Guide.** Each volume owns its pages at their original
  paths. The build regenerates indexes for the selected set. The bare
  Guide displays unavailable references as text and keeps First Steps.
- **Reversible.** Growing a scion replaces the bud's two paths with
  symlinks into `/usr/lib/tamlinux/`. `tam uninstall --self` takes the
  rootstock back to bare.
