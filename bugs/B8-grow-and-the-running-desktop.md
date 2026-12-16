# B8 — Grow's desktop check stops the wrong things

- **Status:** Reported
- **Severity:** medium
- **Affected versions:** command 0.88.2 and earlier
- **Fixed in:** Open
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

Open. Needs tests for a running version that is not current, previous or
anchor, and for uninstall and chop with a desktop started from a console.
