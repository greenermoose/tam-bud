# Guided installation from the bud

**Plan status:** In progress
**Reviewed:** 2026-12-16
**Scope:** Tamlinux 0.8.x on Arch, with Alpine with OpenRC at 0.8.8 and Void
with runit at 0.8.9. Tamlinux 0.8.4 carries command 0.85.0 and Guide 0.163.1.
**Authority:** Fred approved this direction on 2026-12-14. See
[product milestones](https://github.com/greenermoose/tamlinux/blob/dev/plans/P34-bear-swamp.md).
**Next action:** the [next slice](#next-slice-write-and-rehearse-the-instructions)
of TCK39.4 for Tamlinux `0.8.6` (M7): write the container instructions and
rehearse them. TCK39.3 is in Test with Tamlinux `0.8.5`.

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

**Where it stands (2026-12-16).** The code is done in command 0.89.1. The
command sequence below ran from public sources in a fresh, unprivileged
container on `bosgame`, limited to 4 GB of memory and 8 threads. It took
3m15s, peaked at 3.4 GB with file cache, and passed all six checks. The
instructions for a person are not written. Nothing has run on macOS or
Windows.

### Next slice: write and rehearse the instructions

One agent can finish this on `bosgame` without Fred. It changes
documentation only.

**Write** a new Volume 0 page, `knowledge/tamlinux/container.html`, linked
from `install.html`, and the same content as a new section of
`docs/install-help.txt`. Use `install-blockers.html` as the model for page
metadata and read `../tam-alot/docs/corpus-authoring.md` first. Cover, in order:

1. What this gives you: command-line programs in a container, with no
   desktop.
2. Installing Podman on macOS and on Windows. Link to Podman's own pages.
   Say that Windows needs WSL 2, administrator approval and perhaps a
   restart. Mark both as untested until the host trials. Say the Podman
   machine needs at least 4 GB of memory, and how to check it; its default
   may be lower.
3. The build and install commands below.
4. The six checks below.
5. Removing the container and image, then the Podman machine if it was
   created only for this.
6. What to do when a step fails: too little memory, no network, an ARM
   computer without x86_64 emulation, and a missing `BUILD_USER`.

**Commands that worked.** Keep each on one line with no shell variables, so
the same text works in PowerShell, zsh and Bash:

```
podman run -d --name tamlinux-trial --hostname tamlinux-trial --platform linux/amd64 docker.io/library/archlinux@sha256:02487d5634a88ef78f93874fa4008dfd60c20cd785cb7dccb0757b130cf49662 sleep infinity
podman exec tamlinux-trial pacman -Syu --noconfirm --needed base-devel git luajit pkgconf ncurses zlib
podman exec tamlinux-trial useradd -m builder
podman exec -u builder -w /home/builder tamlinux-trial git clone https://github.com/greenermoose/libtam.git
podman exec -u builder -w /home/builder/libtam tamlinux-trial git checkout a5b61e1ebabe180b2d49117ef938ad6b55825788
podman exec -u builder -w /home/builder tamlinux-trial git clone https://github.com/greenermoose/tam-bud.git
podman exec -u builder -w /home/builder/tam-bud tamlinux-trial git checkout b433a6a0f77a8115b5f42f7a05e5f7df5a26fbfe
podman exec -u builder -w /home/builder/tam-bud tamlinux-trial make
podman exec -it -w /home/builder/tam-bud tamlinux-trial make install BUILD_USER=builder CULTIVAR=14beb9484a95585d1d3a4814b1e545e95372d259
```

The last command asks for the source and for confirmation; the rehearsal
added `YES=1` to skip both. Run each check as the build user in a login
shell:

```
podman exec -u builder -w /home/builder tamlinux-trial bash -lc "tam --version"
```

Repeat it with `tam grow verify`, `tam look --pipe`,
`tam show tamlinux/install.html --pipe`, `tam-clam -c 'echo hello'` and
`tam-edit --version`. Remove everything with `podman rm -f tamlinux-trial`
and `podman rmi` followed by the image name.

**What the pins mean.**

| Pin | Value | Why |
| --- | --- | --- |
| Arch image | the digest above, `linux/amd64` | Fixes the starting image only. `pacman -Syu` then installs that day's Arch packages, so record the date of each run. |
| `tam-bud` | `b433a6a` (0.89.1) | The first version whose container install reads the cultivar's package list. A page cannot name its own commit, so name this one or a later code commit. |
| `libtam` | `a5b61e1` (0.30.2) | Matches `source-build.json` at that `tam-bud` commit. |
| Cultivar | `14beb94` (0.8.5) | The recorded delivery. It changes to 0.8.6 after Fred asks for that candidate. |

**Traps already found.**

- `tam-clam` and `tam-edit` are in `/usr/bin/tamlinux`, which only a login
  shell has on its `PATH`. Without `bash -l` they exit 127.
- Run `make` as the build user. As root it leaves files the build user cannot
  write, and the install stops.
- The 0.8.5 cultivar installs `tam` 0.87.0. Inside the container its
  `tam look` still shows the host's hardware and four warnings (`pkexec`,
  Btrfs, `systemd`, graphics), and its `tam grow uninstall` fails because no
  login service runs. Say the warnings do not matter here, and undo by
  removing the container. Both are fixed in 0.8.6, not here.
- Do not change `components.lock` or `VERSION` in `tamlinux`. While `VERSION`
  is 0.8.5, Grow refuses a lock that differs from the recorded 0.8.5
  delivery. Pinning 0.8.6 waits for Fred's Package request.
- Keep `--memory` and `--cpus` out of the instructions. They are rehearsal
  limits, and Podman refuses more CPUs than the machine has.

**Rehearse.** Commit and push the pages to `dev`. Then start over in a fresh
container using only the text in `docs/install-help.txt`, adding
`--memory 4g --memory-swap 4g --cpus 8` to the first command. If you must do
anything the text does not say, fix the text and start over. Remove the
container and image, and leave the other Podman images alone.

**Done when:**

- The page and the plain text agree and contain the same commands.
- The fresh rehearsal finishes from the text alone and all six checks exit 0.
- The corpus version takes a minor bump in every place `AGENTS.md` lists, and
  `make corpus-and-test` and `make check-repo` pass.
- TCK39.4, `work/WHATNOW` and a new `work/` record say what happened, with the
  time, peak memory and date.

**Then stop.** Tell Fred the instructions are ready. The next moves are his:
asking for the 0.8.6 candidate, then the macOS and Windows trials in
Plan 72, step 6.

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
4. Write the instructions, then rehearse them: the next slice above.
5. After Fred's Package request for 0.8.6, change the cultivar pin, and the
   `tam-bud` and `libtam` pins if needed, and rehearse once more. Drop the
   notes about `tam look` warnings and `tam grow uninstall` if the new
   cultivar fixes them.
6. Hand over for the macOS and Windows trials.

**Done when** a fresh container, with no host folders, devices or added
privileges, completes `make install` from the instructions alone with the
0.8.6 cultivar, and all six checks exit 0 as the ordinary user.

**Watch out.** Test in a real container, not only with fixtures. The first
login-check fix passed its unit test and failed in a container, because Arch
package hooks create `/run/systemd/sessions` empty. The macOS trial runs on an
M1 Mac and must emulate x86_64, which is still unproved.

## Current boundary

Bear Swamp `0.8.4` is in Run and `0.8.5` is in Test. Source access over all
three paths, guided `make` / `make install`, stump-cut safety and repeat
installs are proved. `0.8.4` was verified on three PCs, a `MacBookPro9,2`, a
`MacBookAir6,1` and a `MacBookPro11,3`, and runs with software rendering on a
`MacBook5,1`. The wired USB-Ethernet link to the Macs without Ethernet is
unproved. Grow now allows vendor files under `usr/lib/modprobe.d`, used by the
`nouveau.atomic=1` default in `0.8.5`. The `0.8.6` container trials remain
open. Never infer support from a boot or a successful
build alone.
