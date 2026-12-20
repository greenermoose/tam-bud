# Building a desktop with native input

Develop notes, 2026-12-19.

Grow installs libtam-keymap before the compositor and graphical session.
libtam 0.31.0 added the shared Compose table there. Pin these together:
libtam 0.31.1, tam-atom 0.6.2, tam-last 0.3.17, tam-twig 0.4.29,
tam-keys 0.2.9, tam-math 0.1.3 and tam-ring 0.4.2, or later. An older
libtam stops the newer programs at compile or link time. Grow's order
needs no change: it installs libtam-keymap before it builds Ta. Compiling
the table needs stock Lua 5.5, which Grow already requires. Grow does
not process keystrokes.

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
