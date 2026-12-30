# B8 — Grow's desktop check stops the wrong things

- **Status:** Fix available
- **Severity:** medium
- **Affected versions:** command 0.124.2 and earlier
- **Fixed in:** command 0.124.3
- **Reported:** 2026-12-16, Claude, from a question Fred asked
- **Found by:** Reading the code and one check on a live desktop. The
  deletion cases have not been reproduced.

Fred asked for this in the backlog on 2026-12-16. It is not scheduled and
does not block Tamlinux 0.8.6.

## What happens

Before a live install, rollback, uninstall or chop, `check_console` in
`grow/lua/tam_grow/transaction.lua` refuses when `loginctl` lists a
graphical session.

- It does not see a desktop started from a text console. Its session type is
  `tty`, which the check allows.
- It would refuse an ordinary install from a desktop started by a graphical
  login screen, although that install is harmless: each version has its own
  directory and the previous one is kept.
- After two installs without restarting the desktop, `Installation:prune`
  can delete the version the desktop is running from. It keeps only the
  current, previous and anchor versions.
- Uninstall and chop can delete the running desktop's files.

## What should happen

- **Install:** allowed while the desktop runs. Afterwards, say that
  restarting the desktop starts the new version.
- **Pruning:** keep any version a running program was started from.
- **Uninstall and chop:** refuse while the desktop runs, however it was
  started.
- **Rollback:** decide with Fred. It keeps both versions, so the install rule
  probably fits.

## Steps to reproduce

Start the desktop from a text console and run `loginctl list-sessions`, then
`loginctl show-session -p Type --value <id>`. It prints `tty`.

Reproduce the deletion cases only in an isolated root or a container.

## Cause

Session type describes how a login began, not what runs in it. Looking for a
process whose `/proc/<pid>/exe` is inside `/usr/lib/tamlinux/versions/` would
answer both questions: whether a desktop runs, and from which version.

## Fix and verification

Fixed in command 0.124.3 (`grow/lua/tam_grow/transaction.lua`):
- Scans `/proc/<pid>/exe` for processes under `/usr/lib/tamlinux/versions/<digest>/` and for running `tam-pane`/`tam-dock` binaries alongside the existing `loginctl` check.
- `Installation:prune` retains any version digest with a running process (except during `uninstall`, which already refuses while the desktop runs).
- `install_plan` and live `rollback`/`resume` are allowed while the desktop runs and print a note to restart the desktop; `uninstall` and `tam chop --apply` refuse while a desktop is running, including one started from a text console.
- Regression tests in `tests/grow/test_transaction.lua` cover console-started desktop detection via `/proc` and retaining a running generation that is neither current, previous, nor anchor. Not yet checked in a build Fred runs.
