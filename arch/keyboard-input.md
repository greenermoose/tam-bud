# Building a desktop with native input

Develop notes, 2026-12-19.

Grow installs libtam-keymap before the compositor and graphical session.
A future shared Compose table can follow that dependency. Pin the
library change first, keep the old terminal and Ta APIs during migration,
then verify all three consumers before retiring local tables. Grow
does not process keystrokes.

The clean Arch package provides the marker
`/usr/share/chromium-tamlinux/profile`. Only that profile substitutes
the local Chromium package and its native portal policy for the stock
browser and GTK portal requirement. The session must provide
`tam-input` and `tam-file-portal-picker`. Keep the stock dependency
checks for existing installs and preserve user-owned flag files.

A successful preflight establishes package and file presence. Test
actual composition and file selection through the Wayland session
separately. Repeat the dependency audit after adding an optional input
engine, since a configuration panel can pull a toolkit back in.
