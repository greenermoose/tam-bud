# tam-bud roadmap

Each milestone has a version number. VERSION tracks the program, not the
repository's documents: a layout or documentation change leaves it as it
is. Work happens on branch `dev`; `test` and `main` move only on Fred's
word.

**Current version:** 0.1.0 (the non-pacman bud; development continues on
`dev`).

## Decided

- The bud installs only `/usr/bin/tam` and `/usr/share/doc/tamlinux/` on
  a bare rootstock. No package manager, and no `/usr/lib/libtam*` files.
- The grown scion lives in one immutable tree under `/usr/lib/tamlinux/`,
  exposed through four atomic symlinks so rollbacks are fast.
- The build inputs are libtam and tam at the commits pinned in
  `components.lock`; the initial docs subset is named by `bud-docs.list`.

## Milestones

### 0.1.0: the bud (done)

- Stage a standalone `/usr/bin/tam` with `libtam.a` linked in statically.
- Stage the initial Tamlinux documentation under
  `/usr/share/doc/tamlinux/`.
- Pass the bare-rootstock lifecycle test: install, read docs, grow,
  upgrade, roll back, uninstall the scion, then `tam uninstall --self`.

### 0.2.0: the repository follows the standard (done, documents only)

- README, COPYRIGHT, LICENSE, ROADMAP.md, UPSTREAM.md, AI-BLAME.md, the
  folder READMEs and `work/WHATNOW`, with the build source in `src/`.
- `tools/idol-check` passes. No program change, so VERSION stays 0.1.0.
- Done 2026-11-20; recorded in `work/W1-tam-idol-standard`.

### 0.3.0: keep the bud current (planned)

- Refresh `components.lock` when libtam or tam reach a suitable commit,
  and extend `bud-docs.list` as the knowledge corpus grows.
- Acceptance: `make test REPOS=..` passes on the new pins, and the bud
  still installs only its two artifacts.

### 1.0.0: a release that uses the bud (planned)

- The bud is used by a Tamlinux release. Moving `main`, tagging and
  releasing need Fred's word; nothing here grants it.

## How a milestone is done

A milestone is done when its acceptance checks pass and Fred has tried
the build. When a milestone changes the program, bump VERSION in the
same change and update the current version here.
