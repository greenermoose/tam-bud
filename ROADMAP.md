# tam-bud roadmap

`tam-bud` is Tamlinux's rootstock-agnostic bootstrap installer staging
standalone `/usr/bin/tam` and `/usr/share/doc/tamlinux/` on a bare
rootstock.

- **Current version:** `0.1.0` (branch `dev`)
- **Progress:** 1 phase in progress (P1: 0.1.0–0.2.0 done; 0.3.0 and 1.0.0 planned)
- **Versioning:** `VERSION` tracks the program, not repository layout or
  documentation changes. `test` and `main` move only on Fred's word.

## Phase summary

| Phase | Versions | Goal | Plan | Status |
| --- | --- | --- | --- | --- |
| **P1** | 0.1.0–1.0.0 | Static two-path rootstock bootstrap, standard repo layout, pin refreshes, and Tamlinux release adoption | [P1-bud.md](plans/P1-bud.md) | In progress |

## Decided

- The bud installs only `/usr/bin/tam` and `/usr/share/doc/tamlinux/` on
  a bare rootstock (no package manager, no `/usr/lib/libtam*`).
- The grown scion lives in one immutable tree under `/usr/lib/tamlinux/`,
  exposed through four atomic symlinks for fast rollbacks.
- Build inputs are `libtam` and `tam` pinned in `components.lock`; the
  initial docs subset is listed in `bud-docs.list`.

## Phases and milestones

### Phase P1: The bud and its repository (0.1.0–1.0.0) — [P1-bud.md](plans/P1-bud.md)

| Version | Milestone | Status |
| --- | --- | --- |
| **0.1.0** | Standalone `/usr/bin/tam` with static `libtam.a`, initial docs subset, and bare-rootstock lifecycle test (grow, upgrade, rollback, uninstall) | Done |
| **0.2.0** | Repository follows `tam-idol` standard (layout/docs only; program `VERSION` stays `0.1.0`) | Done (2026-11-20) |
| **0.3.0** | Refresh `components.lock` pins and `bud-docs.list` as `libtam`, `tam`, and the corpus evolve | Planned |
| **1.0.0** | A Tamlinux release uses `tam-bud` (moving `main`, tagging, and releasing require Fred's word) | Planned |

## How a milestone is done

A milestone is done when its acceptance checks in the phase plan pass and
Fred has tried the build. When a milestone changes the program, bump
`VERSION`, update the phase plan's status, and update this roadmap in the
same change.
