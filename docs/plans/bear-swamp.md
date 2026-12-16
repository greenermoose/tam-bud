# Guided installation from the bud

**Plan status:** In progress
**Reviewed:** 2026-12-16
**Scope:** Tamlinux 0.8.x on Arch, with Alpine with OpenRC at 0.8.8 and Void
with runit at 0.8.9. Tamlinux 0.8.4 carries command 0.85.0 and Guide 0.163.1.
**Authority:** Fred approved this direction on 2026-12-14. See
[product milestones](https://github.com/greenermoose/tamlinux/blob/dev/plans/P34-bear-swamp.md).
**Next action:** TCK39.4 for Tamlinux `0.8.6` (M7): let the guided install
finish in a container. TCK39.3 is built and in Test with Tamlinux `0.8.5`.

## User experience

Start with a bootable Linux rootstock. Obtain the small `tam-bud` checkout
and its build prerequisites. From that directory run `make`, then
`make install`. The bud should inspect the computer, explain what it found,
guide the user through installation and verify the result. Ask for explicit
confirmation before changing the system. This is the 0.8.x goal. Today
plain `make install` in tam-bud installs a development command and Guide.

The first three installations were on computers that previously ran Windows.
Four older Intel Macs followed in 0.8.2 to 0.8.4. Stock media
and initial Linux setup belong to the distribution. Help must still cover
problems that prevent the bud from starting.

Bear Swamp starts on Arch Linux on x86_64, then proves Alpine with OpenRC at
0.8.8 and Void with runit at 0.8.9. Keep package installation and service
management specific to the rootstock.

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

Initial entries cover the early SATA stall on one Mac (first recorded as a
MacBookPro9,2, later identified as a Late 2008 MacBook5,1) and
missing BCM4360 networking on MacBookAir6,1 and MacBookPro11,3.
[Plain text](../install-help.txt) mirrors the two Volume 0 pages.
Check both representations together whenever either changes. Add fixture
tests for detected failures and compare probe guidance with real hosts.
A person following only supplied instructions must be able to finish or
explain the stop. Repeat all three source paths on the final candidate.
Container isolation remains a separate product requirement.

## TCK39.4 — Guided install in a container (Tamlinux 0.8.6)

A person on macOS or Windows follows one set of instructions and ends with
Tamlinux's command-line programs working in a container. The desktop is out
of scope.

**Where it stands (2026-12-16).** Steps 1 and 2 are done in command 0.89.0.
In a fresh, unprivileged Podman container from the official Arch image,
`make install BUILD_USER=builder CULTIVAR=origin/dev YES=1` completed all
five guided steps without `pkexec` or separate commands, passed all six core
command checks as the ordinary user, showed zero container-inapplicable
warnings in `tam look`, and uninstalled cleanly. Step 3 (container recipe) is
next.

**Proposed design.** Start the guide as root and name an ordinary user for
the parts that must not run as root:

| Guide step | Runs as |
| --- | --- |
| 1. Fetch and verify sources | the build user |
| 2. Install Arch packages | root |
| 3. Build and stage | the build user |
| 4. Apply | root |
| 5. Verify | the build user |

- Add `--build-user NAME` to `tam grow guide` and `BUILD_USER=` to
  `make install`. Without it, root should stop **before step 1** and explain
  the choice. Today it stops at step 3, after installing packages.
- Run steps 1, 3 and 5 through the existing `fetch`, `check-sources`, `build`
  and `verify` actions with `/usr/bin/runuser -u NAME --`. `util-linux`
  supplies it, and it needs no setuid program in the container.
- Reject an unknown user, root itself, and a source or work directory that
  user cannot write. Set `HOME` for the user, because verify reads it.
- Root must not trust the build user's stage blindly. Keep the existing
  digest check and the copy into a root-owned directory before installing;
  `install_live_stage` in `main.lua` already does both.
- Leave the `pkexec` route unchanged for ordinary computers.

Rejected: passwordless `sudo` in the container, which adds a setuid
dependency and a second privilege route; and allowing builds as root, which
weakens a deliberate rule everywhere.

**Steps.**

1. **Done (command 0.89.0).** Built `--build-user` (`BUILD_USER=`) with
   tests in `tests/grow/test_guide.lua` covering every rejected input,
   per-step user dispatch via `runuser` with `HOME`, and the unchanged
   `pkexec` route. Verified end-to-end in a fresh unprivileged Podman
   container.
2. **Done (command 0.89.0).** Corrected the messages that mislead in a
   container:
   - Treated `operstate=unknown` as undecided so the guide tries the source.
   - Replaced the Snapper suggestion with removing the container.
   - Detected containers via `/run/.containerenv`, `/.dockerenv`, and
     `$container` in `tam look` and the guide, suppressing host hardware
     probes and marking `pkexec`, Btrfs, `systemd`, DRM, and host hardware
     checks as not applicable in a container. Tested with Podman, Docker,
     and `$container` fixtures plus a real Podman container.
3. Add the container recipe. Pin the Arch image by digest, give it a fixed
   host name because the install plan records one, and name an exact cultivar
   version. Without one, Grow takes `tamlinux` `main`, which was 0.8.4.
4. Write the instructions in Volume 0 and `docs/install-help.txt` together:
   install the container program, build, check, remove, and what to do when a
   step fails.
5. Repeat the whole install in a fresh container from the published
   instructions only, then hand over for the macOS and Windows trials.

**Done when** a fresh container, with no host folders, devices or added
privileges, completes `make install` from the instructions alone, and these
exit 0 as the ordinary user: `tam --version`, `tam grow verify`,
`tam look --pipe`, `tam show` on an offline page, `tam-clam -c`, and
`tam-edit --version`.

**Watch out.** Test in a real container, not only with fixtures. The first
login-check fix passed its unit test and failed in a container, because Arch
package hooks create `/run/systemd/sessions` empty. The macOS trial runs on an
M1 Mac and must emulate x86_64, which is still unproved.

## Current boundary

Bear Swamp `0.8.0` is in Run and `0.8.4` is in Test. Source access over all
three paths, guided `make` / `make install`, stump-cut safety and repeat
installs are proved. `0.8.4` was verified on three PCs, a `MacBookPro9,2`, a
`MacBookAir6,1` and a `MacBookPro11,3`, and runs with software rendering on a
`MacBook5,1`. The wired USB-Ethernet link to the Macs without Ethernet is
unproved. Grow now allows vendor files under `usr/lib/modprobe.d`, used by the
`nouveau.atomic=1` default on `dev`. `0.8.5` diagnostics and `0.8.6`
container trials remain open. Never infer support from a boot or a successful
build alone.
