# Guided installation from the bud

**Plan status:** In progress
**Reviewed:** 2026-12-14
**Scope:** Tamlinux 0.8.x on Arch. Command 0.82.0 and essential Guide 0.162.0.
**Authority:** Fred approved this direction on 2026-12-14. See
[product milestones](https://github.com/greenermoose/tamlinux/blob/dev/plans/P34-bear-swamp.md).
**Next action:** Prove source access from a bare Arch console over the Internet,
  a direct local link and removable media with networking disabled.

## User experience

Start with a bootable Linux rootstock. Obtain the small `tam-bud` checkout
and its build prerequisites. From that directory run `make`, then
`make install`. The bud should inspect the computer, explain what it found,
guide the user through installation and verify the result. Ask for explicit
confirmation before changing the system. This is the 0.8.x goal. Today
plain `make install` in tam-bud installs a development command and Guide.

The first three installations were on computers that previously ran Windows.
Four older Intel Macs are the next test of the same process. Stock media
and initial Linux setup belong to the distribution. Help must still cover
problems that prevent the bud from starting.

Bear Swamp targets Arch Linux on x86_64. Keep package installation and
service management specific to the rootstock. Alpine with OpenRC and Void
with runit are scheduled for initial trials in 0.10.

## TCK39.1 — Getting started (Tamlinux 0.8.1)

A person installing alone can fetch public repositories and native
packages over the Internet. At an install fest a nearby computer can
supply the same material over a direct link or on removable media.
The latter must work with every target network interface unavailable.
Include the bud itself, build tools, pinned public Git sources, package
metadata, dependencies, required firmware and offline instructions.
Check availability and integrity before installation. Explain missing
items and how to retry without silently going online. No private checkout,
personal credentials, AI assistant or running Tamlinux desktop is required.

Choose the source independently of the installation type. Exercise clean,
bare-rootstock and in-place installs across the hardware trials. SSH with
a local mirror is one useful direct-link option.

Start with an empty cache. Document how to obtain the first checkout and
its prerequisites before any bud code can run. Compare every component
against components.lock and the selected public delivery, check native
package signatures and test interrupted copies, missing pins and damaged
media. Name the missing item, source and next action. Repeat disconnected
without falling back to a remote server.

## TCK39.2 — Guided growth (Tamlinux 0.8.2–0.8.4)

Use the existing static libtam build and Volume 0. Keep the bootstrap
payload to the command and essential documentation. Identify the minimal
inputs from source-build.json and provide access to Grow's LuaJIT modules
from the checkout. Prove a fresh host needs neither installed libtam nor
Volume 1. Keep explicit PREFIX development and DESTDIR packaging paths
noninteractive and independent of guided installation.

Use tam look and Grow preflight to explain the detected hardware, storage,
network interfaces, firmware needs and compatible Linux base. Offer the
available sources and show the delivery, target, prerequisites, proposed
changes and recovery point. Cancellation must leave the system untouched.
After confirmation show progress, stop on errors with retry or rollback
guidance and finish with tam grow verify and a desktop check. Preserve
connectivity during stump cuts. Exercise the pilot Mac, other Macs and
previously installed PCs. Record time and manual steps on repeat trials.

## TCK39.3 — Diagnosis and acceptance (through Tamlinux 0.8.5 and final review)

Record each new installation blocker when encountered. Give the visible
symptoms, affected hardware and stage, checks possible with the supplied
materials, known facts and remaining uncertainty. Explain tested remedies,
untested options, when to stop and how to retry. Say when no workaround
is known. Keep equivalent help in the essential Guide and plain text
readable on a nearby computer before the target boots.

A reproducible hardware stop can close an individual assessment after
Fred reviews and accepts the evidence. Keep the machine unsupported until
it passes installation and operational checks. Missing materials, software
defects and untested routes remain open. Each route needs a successful
installation on working hardware.

Initial entries cover the early SATA stall on one MacBookPro9,2 and
missing BCM4360 networking on MacBookAir6,1 and MacBookPro11,3.
[Plain text](../install-help.txt) mirrors the two Volume 0 pages.
Check both representations together whenever either changes. Add fixture
tests for detected failures and compare probe guidance with real hosts.
A person following only supplied instructions must be able to finish or
explain the stop. Repeat all three source paths on the final candidate.
Container isolation remains a separate product requirement.

## Current boundary

Bear Swamp 0.8.0 established cultivar selection and inventory. The first
help pages are in Develop. Guided Make targets, transfer automation and
hardware-specific detection remain open. Never infer support from a boot
or a successful build alone.
