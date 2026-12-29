# Guided installation from the bud

**Plan status:** In progress
**Reviewed:** 2026-12-16
**Scope:** Tamlinux 0.8.x on Arch, with Alpine with OpenRC at 0.8.8, Void
with runit at 0.8.9 and Gentoo with OpenRC at 0.8.10. Tamlinux 0.8.4 carries command 0.85.0 and Guide 0.163.1.
**Authority:** Fred approved this direction on 2026-12-14. See
[product milestones](https://github.com/greenermoose/tamlinux/blob/dev/plans/P34-bear-swamp.md).
**Next action:** [tam-zest slice 1](https://github.com/greenermoose/tam-zest/blob/dev/plans/P01-guest-image.md)
tests the desktop in a Linux VM. TCK39.4's instructions and Linux rehearsal
are complete. TCK39.3 is in Test with Tamlinux 0.8.5.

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
0.8.8, Void with runit at 0.8.9 and Gentoo with OpenRC at 0.8.10. Alpine is
the preferred rootstock (D350). Keep package installation and service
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

### Rehearsal on 2026-12-16

Guide 0.166.1 [container page](../../knowledge/tamlinux/container.html)
and [plain text](../install-help.txt) match. Follow section 5 of the text
for the commands. W63 found that the first menu item was local. Enter
`internet` by name. The trial account uses `/build` as its home.

From a fresh rootless Podman container on Linux, the interactive install
of 0.8.5 and all six checks as builder passed in 331 s including prompt
waits. Peak memory was 2.01 GiB including file cache. Only the rehearsal
added `--memory 4g --memory-swap 4g --cpus 8` to `podman run`.
Removed the trial container and image. Neither target platform has run yet.

**What the pins mean.**

| Pin | Value | Why |
| --- | --- | --- |
| Arch image | the digest in section 5, `linux/amd64` | Fixes the starting image only. `pacman -Syu` then installs that day's Arch packages, so record the date of each run. |
| `tam-bud` | `b433a6a` (0.89.1) | The first version whose container install reads the cultivar's package list. A page cannot name its own commit, so name this one or a later code commit. |
| `libtam` | `a5b61e1` (0.30.2) | Matches `source-build.json` at that `tam-bud` commit. |
| Cultivar | `14beb94` (0.8.5) | The recorded delivery. Keep this pin until a newer delivery is chosen for this trial. |

**Traps already found.**

- `tam-clam` and `tam-edit` are in `/usr/bin/tamlinux`, which only a login
  shell has on its `PATH`. Without `bash -l` they exit 127.
- Run `make` as the build user. As root it leaves files the build user cannot
  write, and the install stops.
- The 0.8.5 cultivar installs `tam` 0.87.0. Inside the container its
  `tam look` still shows the host's hardware and four warnings (`pkexec`,
  Btrfs, `systemd`, graphics), and its `tam grow uninstall` fails because no
  login service runs. Say the warnings do not matter here, and undo by
  removing the container. Check both again with any newer delivery.
- Do not change `components.lock` or `VERSION` in `tamlinux`. While `VERSION`
  is 0.8.5, Grow refuses a lock that differs from the recorded 0.8.5
  delivery. Pinning 0.8.6 waits for Fred's Package request.
- Keep `--memory` and `--cpus` out of the instructions. They only imitate the
  Windows laptop during the rehearsal.

### Design and finished steps

**Design, built in 0.89.0.** Start the guide as root and name an ordinary user for
the parts that must not run as root:

| Guide step | Runs as |
| --- | --- |
| 1. Fetch and verify sources | the build user |
| 2. Install Arch packages | root |
| 3. Build and stage | the build user |
| 4. Apply | root |
| 5. Verify | the build user |

- Add `--build-user NAME` to `tam grow guide` and `BUILD_USER=` to
  `make install`. Without it, root stops **before step 1** and explains the
  choice.
- Run steps 1, 3 and 5 through the existing `fetch`, `check-sources`, `build`
  and `verify` actions with `/usr/bin/runuser -u NAME --`. `util-linux`
  supplies it, and it needs no setuid program in the container.
- Reject an unknown user, root itself, and a source or work directory that
  user cannot write. Set `HOME` for the user, because verify reads it.
- Root must not trust the build user's stage blindly. Keep the existing
  digest check and the copy into a root-owned directory before installing;
  `install_live_stage` in `main.lua` already does both.
- Read the cultivar's package list as the build user too. Git refuses to let
  root read that user's clones, and trusting them would let their Git
  configuration run commands as root.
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
3. **Done (command 0.89.1).** Found the pinned command sequence and fixed
   step 2 of the guide, which silently used the bud's built-in package list
   instead of the cultivar's.
4. **Done (Guide 0.166.1).** W63 rehearsed the written instructions.
The next 0.8.6 work is tam-zest slice 1. Fred put
separate Podman trials on macOS and Windows on hold on 2026-12-16. If the delivery changes,
update all three source pins as needed, repeat the six checks in a fresh
container and review the 0.8.5 warnings before any host trial.

**Watch out.** Test in a real container, not only with fixtures. The first
login-check fix passed its unit test and failed in a container, because Arch
package hooks create `/run/systemd/sessions` empty. A proposed macOS trial uses an
M1 Mac and must emulate x86_64, which is still unproved.

## Current boundary

Bear Swamp `0.8.4` is in Run and `0.8.5` is in Test. Source access over all
three paths, guided `make` / `make install`, stump-cut safety and repeat
installs are proved. `0.8.4` was verified on three PCs, a `MacBookPro9,2`, a
`MacBookAir6,1` and a `MacBookPro11,3`, and runs with software rendering on a
`MacBook5,1`. The wired USB-Ethernet link to the Macs without Ethernet is
unproved. Grow now allows vendor files under `usr/lib/modprobe.d`, used by the
`nouveau.atomic=1` default in `0.8.5`. `tam-zest` owns the 0.8.6 app trials. Never infer support from a boot or a successful
build alone.
