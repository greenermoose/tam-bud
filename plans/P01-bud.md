# P1: the bud and its repository

- **Status:** in progress; program version 0.1.0
- **Goal:** keep a rootstock-agnostic bootstrap that works from two
  installed paths, in a repository that follows the tam-idol standard.

## Versions

- **0.1.0 (done):** the standalone tam binary with libtam linked in
  statically, the initial doc subset, and the bare-rootstock lifecycle
  test covering grow, upgrade, rollback and uninstall.
- **0.2.0 (done, documents only):** the repository follows tam-idol
  0.2.0. The build source moves from `tools/` to `src/`; no behaviour
  changes, so VERSION stays 0.1.0. Recorded in
  `work/W1-tam-idol-standard`.
- **0.3.0 (planned):** refresh the pinned commits and the doc list as
  libtam, tam and the knowledge corpus move.
- **1.0.0 (planned):** a Tamlinux release uses the bud. Any move of
  `main`, tag or release needs Fred's word.

## Acceptance

- `make test REPOS=..` passes: the build has no shared libtam dependency
  and the lifecycle test passes on a temporary root.
- `../tam-idol/tools/idol-check .` reports no gaps on branch `dev`.
- No file in the repository names a session, a transcript, a home path
  or a private repository.

## Dependencies

The build needs Python 3, GNU Make, a C toolchain, git, and sibling
checkouts of libtam and tam at the pinned commits. Nothing is installed
on the target rootstock except the two bud artifacts.

## Risks

- A pin can name a commit that has been removed from a sibling checkout;
  the build then fails before installing anything. Fix the pin in one
  commit with the test result.
- A new libtam symbol can break the static link. `make check-deps` is
  the guard; keep it in `make test` and `make install`.
- The doc list can name a corpus path that no longer exists. The build
  fails loudly rather than shipping an incomplete doc tree.

## Open points

None.
