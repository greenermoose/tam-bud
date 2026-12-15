# P1: the bud and its repository

- **Status:** In progress. Command 0.86.0, Guide 0.164.0 on `dev`.
  Tamlinux 0.7.27 was the first release grown with tam-bud.
- **Goal:** Keep the command and essential help usable before the desktop.
  The [Bear Swamp plan](../docs/plans/bear-swamp.md) owns the guided
  installation work and acceptance checks.

## Earlier repository milestones

- **0.1.0 (done):** the standalone tam binary with libtam linked in
  statically, the initial doc subset, and the bare-rootstock lifecycle
  test covering grow, upgrade, rollback and uninstall.
- **0.2.0 (done, documents only):** the repository follows tam-idol
  0.2.0. The build source moves from `tools/` to `src/`; no behaviour
  changes, so VERSION stays 0.1.0. Recorded in
  `work/W1-tam-idol-standard`.

Current work follows the [roadmap](../ROADMAP.md). Keep pins current
and prove adoption in a recorded delivery.

## Acceptance

- `make test REPOS=..` passes: the build has no shared libtam dependency
  and the lifecycle test passes on a temporary root.
- `../tam-idol/tools/idol-check .` reports no gaps on branch `dev`.
- No file in the repository names a session, a transcript, a home path
  or a private repository.

## Dependencies

Use the compiler, Make, LuaJIT and library prerequisites listed in
[source-build.json](../source-build.json), Git and the pinned libtam
checkout. Stage only the command and essential Guide with install-bud.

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
