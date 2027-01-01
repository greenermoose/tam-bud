# tam-bud roadmap

`tam-bud` is Tamlinux's rootstock-agnostic bootstrap installer staging
standalone `/usr/bin/tam` and `/usr/share/doc/tamlinux/` on a bare
rootstock.

- **Current version:** `0.132.0` (branch `dev`)
- **Progress:** 1 phase in progress (PH01: bootstrap and Guide split)
- **Versioning:** `VERSION` tracks the program, not repository layout or
  documentation changes. `test` and `main` move only on Fred's word.

**Current Command Version:** `0.132.0`.
**Current Corpus Version:** `0.191.0`.

| Branch | Command / corpus |
| --- | --- |
| `dev` | 0.132.0 / 0.191.0 |

## Bear Swamp installation

Tamlinux `0.8.10` is in Test with command 0.98.5 and Guide 0.188.0;
`0.8.9` (command 0.94.4) and `0.8.8` (command 0.91.10) were tested
previously; `0.8.7` remains in Run (command 0.90.4). The dev table
above tracks this repository’s Volume 0 version separately.
[Guided installation](docs/plans/bear-swamp.md) covers the 0.8 series.
The [tam-zest trial](https://github.com/greenermoose/tam-zest/blob/dev/work/WHATNOW)
closed the M1 trial for 0.8.7 with carries to 0.8.9.

## Phase summary

| Phase | Versions | Goal | Plan | Status |
| --- | --- | --- | --- | --- |
| **PH01** | 0.1.0–1.0.0 | Static two-path rootstock bootstrap, standard repo layout, pin refreshes, and Tamlinux release adoption | [P01-bud.md](plans/P01-bud.md) | In progress |

## Decided

- The bud installs `/usr/bin/tam`, `/usr/bin/tam-go`, `/usr/bin/tam-grow`,
  `/usr/bin/tam-wipe` and `/usr/share/doc/tamlinux/` on a bare rootstock (no
  package manager, no `/usr/lib/libtam*`).
- The grown scion lives in one immutable tree under `/usr/lib/tamlinux/`,
  exposed through atomic symlinks (`usr/bin/tam`, `usr/bin/tam-go`,
  `usr/bin/tam-grow`, `usr/bin/tam-wipe`, `usr/bin/tamlinux`,
  `usr/share/doc/tamlinux`) for fast rollbacks.
- Bootstrap builds pin libtam in `source-build.json`.
  Volume 0 lives in knowledge/.

## Phases and milestones

### Phase PH01: The bud and its repository (0.1.0–1.0.0) — [P01-bud.md](plans/P01-bud.md)

| Version | Milestone | Status |
| --- | --- | --- |
| **0.1.0** | Standalone `/usr/bin/tam` with static `libtam.a`, initial docs subset, and bare-rootstock lifecycle test (grow, upgrade, rollback, uninstall) | Done |
| **0.2.0** | Repository follows `tam-idol` standard (layout/docs only; program `VERSION` stays `0.1.0`) | Done (2026-11-20) |
| **0.3.0** | Refresh `source-build.json` pins and `bud-docs.list` as `libtam`, `tam`, and the corpus evolve | Planned |
| **1.0.0** | A Tamlinux release uses `tam-bud` (moving `main`, tagging, and releasing require Fred's word) | First met by Tamlinux 0.7.27 (2026-12-13); the 1.0.0 number waits for Fred |

| **0.74.0 command** | Command and bootstrap move to tam-bud | Done (released in Tamlinux 0.7.27) |
| **0.74.1 command** | Report Release as unavailable before tam-bud has a Run branch | Done |
| **0.75.0 command** | Migrate scion grow engine, layout builder, and rootstock tools into tam-bud behind `tam grow` / `tam install` | Done |
| **0.96.2 command** | Gentoo preflight no longer requires `xdg-desktop-portal-gtk`; Tamlinux's own portal serves file selection | Done |
| **0.96.3 command** | Grow verify accepts a Gentoo system without a browser | Done |
| **0.97.0 command** | `grow/start.sh` prepares a drive from the Gentoo live system: partitions, minimal glibc Gentoo, Limine; browser required again on Gentoo | Done in a VM |
| **0.98.0 command** | `grow/start.sh grow` takes a prepared Gentoo drive to the Tamlinux desktop | Done in a VM |
| **0.99.0 command** | New kernels join the Limine menu on a prepared Gentoo drive; a USB folder also supplies the files Portage compiles from; the Alpine help installs Limine, not GRUB | Develop, tested in a VM |
| **0.99.1 command** | After a failed `prepare`, the drive is free to be prepared again; a warning from `mount` no longer ends up in the USB folder's name | Develop, tested in a VM |
| **0.99.2 command** | On Gentoo, a chosen mirror or USB folder is the only site for prebuilt packages, and their signatures are required | Develop, tested in a VM |
| **0.99.3 command** | `prepare` gets past a stage3 list that Gentoo's site serves unsigned, by using its other signed list | Develop, tested in a VM |
| **0.105.2 command** | An Alpine image loads CPU microcode and keeps one initramfs, without the link FAT cannot hold | Develop, booted in a VM |
| **0.113.2 command** | Grow and `tam upgrade` name `tam-alot` `4ee195e` | Develop |
| **0.113.1 command** | `/etc/profile.d/tamlinux.sh` prepends `~/.local/bin` to `PATH` when it exists, so local development builds work in login shells on every rootstock including Alpine's `ash` | Develop |
| **0.115.0 command** | An install sets the new system's time zone | Develop |
| **0.115.1 command** | Grow names the Newport Beauty cultivar for 0.9 | Develop |
| **0.115.2 command** | Grow accepts the 0.190.0 Guide revision | Develop |
| **0.116.0 command** | Update a drive with one system, and undo an update from USB | Develop |
| **0.117.0 command** | Grow builds tam-lets, the dock's applets, when a version pins it | Develop |
| **0.120.0 command** | Grow measures staged code and payloads and trims Arch builds | Develop |
| **0.121.0 command** | Grow wires default `tam-balm` console login into `/etc/profile.d/tamlinux.sh` | Develop |
| **0.132.0 command** | Guide window: two-column tables as term lists; two columns by default when wide | Develop |
| **0.131.0 command** | Graphical Guide visual redesign: Contents button, breadcrumb links, segmented columns, article typography | Develop |
| **0.130.1 command** | Graphical Guide breadcrumb, reading menu and column controls | Develop |
| **0.130.0 command** | Reading controls, combined sidebar and optional two-column Guide | Develop |
| **0.129.4 command** | Grow builds `tam-dump` with `atom` and `desktop` for its window (NB89) | Develop |
| **0.129.3 command** | Answer `g` and `Meta+G` in the User Guide window (NB40) | Develop |
| **0.129.2 command** | Handle `Ctrl+G` alongside `g` in the `tam` terminal pager (NB40) | Develop |
| **0.191.0 corpus** | Add offline Guide reference pages (`help/programs/`) for all 20 Tamlinux 0.9 ship and preview programs (NB40) | Develop |
| **0.129.1 command** | Desktop Guide window title and header read `Tamlinux User Guide - <page title>` | Develop |
| **0.129.0 command** | Responsive desktop Guide, reading level picker and page outline | Develop |
| **0.128.0 command** | Open the offline User Guide in a native desktop window | Develop |
| **0.190.2 corpus** | Explain desktop and console Guide navigation on the shared entry pages | Develop |
| **0.127.0 command** | Partition `Makefile` `SRC` into `HELP_SRC`, `GO_SRC`, `GROW_SRC`, and `WIPE_SRC`, exclude `src/upgrade.c` from `build/tam`, and remove unused `upgrade.h`/`install.h` includes from `src/corpus.c` and `src/views.c` (NB38) | Develop |
| **0.126.0 command** | Split `tam-go` (`go`, `start`, `run`) into a standalone binary linking `libtam` only via `src/run_cmd.c` and `src/doc_avail.c`, forward `go`/`start`/`run` from `tam` via `execv`, and complete the four-binary `install-bud` and Grow symlink layout (NB37, Q1) | Develop |
| **0.125.0 command** | Split `tam-grow` and `tam-wipe` into standalone binaries linking `libtam` only, forward matching `tam` subcommands via `execv`, install all three in `install-bud` (Q1), and symlink them unconditionally in Grow (NB36) | Develop |
| **0.124.8 command** | Accept `tam-alot` `f95a1347aaf7` in `source-build.json` for Tamlinux 0.9.5 | Develop |
| **0.124.7 command** | Grow describes tam-pane as a tiling Wayland compositor in the component list. | Develop |
| **0.124.6 command** | Grow builds `tam-edit`, `tam-view` and `tam-file` with `tam-atom` and installs their desktop entries | Develop |
| **0.124.5 command** | Use `lua5.5` across `tam-bud` Makefile, Grow, scripts, and tests; `grow/start.sh` tries `lua5.5`/`lua55` first with `5.4` fallback | Develop |
| **0.124.4 command** | Grow `layout.lua` rewrites `#!/usr/bin/env lua5.5` and bare `lua5.5` to `/usr/bin/lua5.5`, and `session.lua` dispatches `#!/usr/bin/env lua5.5` | Develop |
| **0.124.3 command** | Fix B8: Grow detects console-started desktops via `/proc`, allows install/rollback while running, and keeps running versions during prune | Develop |
| **0.124.2 command** | Grow accepts the 0.191.3 Guide revision of `tam-alot` | Develop |
| **0.190.1 corpus** | The rootstock entry names Alpine (preferred), Arch, Gentoo and Void | Develop |
| **0.124.1 command** | New installs load the session settings from `~/.local` when they are there | Develop |
| **0.124.0 command** | A program in `~/.local/bin` comes before the packaged one in logins, services and `tam run` | Develop |
| **0.123.0 command** | Grow installs the Noto Emoji font that `tam-stem` 0.3.36 supplies | Develop |
| **0.122.0 command** | Grow writes `components.json`, each component's version and release notes, for the dock | Develop |
| **0.121.3 command** | Grow builds Gentoo's `isync` with SASL, so mail can sign in with a token | Develop |
| **0.121.2 command** | Grow accepts the `tam-alot` revision that Tamlinux 0.9.3 pins | Develop |
| **0.121.1 command** | Grow no longer asks for `grim` or `slurp`; `tam-twig` 0.4.80 builds its own tools | Develop |
| **0.119.1 command** | Grow accepts the 0.191.1 Guide revision | Develop |
| **0.119.0 command** | Grow builds tam-glot and tam-taos when a version pins them | Develop |
| **0.118.0 command** | Grow builds independent components together and hashes files in batches | Develop |
| **0.114.3 command** | A new Arch image enables `systemd-resolved`, so names resolve | Develop |
| **0.114.2 command** | On Void and Gentoo the welcome prints once before login | Develop |
| **0.114.1 command** | A `tam-image-update` of Tamlinux builds with the `tam-bud` it pins and keeps it for the next update | Develop |
| **0.114.0 command** | `tam-image-update` takes its files and Git repositories from `/etc/tamlinux/mirrors` when that file is there | Develop |
| **0.113.0 command** | Grow builds `tam-balm`, the text console, when a cultivar pins it | Develop |
| **0.112.1 command** | After a power cut during an update, `tam grow resume` and `rollback` run, and the build cache holds no half-written files | Develop |
| **0.112.0 command** | `tam-image-update` updates the running system's packages, Tamlinux or both, saves a copy for recovery, and checks the whole Limine menu | Develop |
| **0.111.1 command** | On Arch, Alpine and Void, Grow installs packages from the mirror it was given, and refreshes Void's package list first | Develop, tried in containers |
| **0.111.0 command** | `image check-boot` checks four Limine sections, their startup files and free space on the shared boot partition | Develop |
| **0.110.0 command** | `image replace` writes one system of a shared drive again from a new image and keeps its people, passwords and home folders; `image undo` and `image drop-old` finish it | Develop, tested in a VM |
| **0.109.4 command** | Grow checks the staged keyboard archives and the dependencies of tam-input and tam-macro (KB28) | Develop |
| **0.109.3 command** | Restoring an image from a systemd system leaves the new drive closed | Develop |
| **0.109.2 command** | Images can be built in a container without root | Develop |
| **0.109.1 command** | Tamlinux 0.8.11 and older, which have no `chronyd`, can be grown on Void and Gentoo again | Develop |
| **0.109.0 command** | `image restore` and `image send` can encrypt the drive, and every system asks for its passphrase at the start | Develop, tested in a VM |
| **0.108.3 command** | `chronyd` sets the clock from the network on Void and Gentoo | Develop |
| **0.108.2 command** | Alpine gets the time zone files, and its clock is set from the network | Develop |
| **0.108.1 command** | Guide pages open about three times faster; the suite no longer pauses | Develop |
| **0.108.0 command** | Grow changes the live system only with --apply, and --dry-run never does work | Develop |
| **0.107.1 command** | The release build gives tam-last tam-atom's folder; tam-last 0.3.27 needs it | Develop |
| **0.107.0 command** | `image send` installs over the network through SSH; `image restore` reads each system back; Alpine images carry `sfdisk` and `blkid` | Develop |
| **0.106.3 command** | The install help covers preview, stops and recovery for `image restore` | Develop |
| **0.106.2 command** | A Void kernel install no longer reports a menu error | Develop, VM |
| **0.106.1 command** | `image restore` accepts its `--image` arguments | Develop |
| **0.106.0 command** | One restore puts up to four images on one drive | Develop |
| **0.105.3 command** | A Void image has `ping` | Develop, offline package install only |
| **0.105.1 command** | `image restore` names the boot partition's file system when it mounts it | Develop, restored in a VM |
| **0.105.0 command** | `image build` and `image restore` accept Void | Develop, built, restored and booted in a VM |
| **0.104.0 command** | `image build` makes an Alpine image, and `image restore` accepts one | Develop, built in a container |
| **0.103.0 command** | `image build` and `image restore` work for Arch; Grow's preflight accepts the native browser's portal file under `/etc` | Develop, installed in a VM |
| **0.102.5 command** | Grow's administrator steps accept the password on a text console on Arch | Develop, installed in a VM |
| **0.102.4 command** | A Gentoo image leaves out about 930 MiB of firmware that Arch does not install by default | Develop, built and booted in a VM |
| **0.102.3 command** | Alpine and Void need no GTK portal: verify checks our file picker there, and Alpine accepts `chromium-tamlinux` for `chromium` | Develop, unit tests only |
| **0.102.2 command** | Gentoo installs Noto in regular, bold and italic only, 55 MiB instead of 445 | Develop, installed in a clean Gentoo system |
| **0.102.1 command** | Grow asks Void for `libgbm-devel`, `gcc` and Noto Sans Mono in place of `MesaLib-devel`, `base-devel` and DejaVu | Develop, built in clean Void and Arch systems |
| **0.102.0 command** | `grow/start.sh image build` makes a Gentoo image with Tamlinux already grown, and `image restore` writes it to a drive with its own identity. Gentoo no longer installs GTK or Qt | Develop, tested in a VM |
| **0.101.0 command** | `grow/start.sh image` shows the layout of one drive for all four Linux rootstocks and checks the room to build an image; it writes nothing | Develop, previewed on one drive |
| **0.100.0 command** | `grow/start.sh grow --git-base URL` clones every repository from that address instead of GitHub | Develop, fetch tested offline |
| **0.98.6 command** | Grow can update an installed system to a newer revision named by its hash | Develop |
| **0.98.5 command** | `grow/start.sh grow` lets the user set brightness, and draws in software on a GeForce 9400M | Settings in use on a MacBook5,1 |
| **0.98.4 command** | Gentoo preflight and verify require the icon font | Develop |
| **0.98.3 command** | Pin the `tam-alot` corpus 0.188.0 in `source-build.json` | Develop |
| **0.98.2 command** | Portage stops flushing the drive after every package | Same setting in use on a MacBook5,1 |
| **0.98.1 command** | `grow/start.sh` works under a private umask and writes faster to slow USB drives | Done in a VM |
| **0.96.1 command** | Fix Gentoo `GENTOO_MIRRORS` URL (drop redundant `/distfiles`) in `guide.lua`, `main.lua`, `install-help.txt`, and `test_guide.lua`; fix `net-wireless/b43-fwcutter` category typo in `install-help.txt` | Develop |
| **0.96.0 command** | Enable Gentoo/OpenRC guided Grow (`guide`, `sources`, `build`, `verify`, `deps`, `transaction`) with `--pkg-url` mirror checks and independent public Git fetch, reject `local`/`media`/`chop`/`pack-media`/`serve`, isolate non-Arch build caches under `<work>/cache/<rootstock>`, add bounded `--jobs N`, handle stock Gentoo `/etc/issue`, and add reversible OpenRC `NetworkManager` handover | Develop |
| **0.95.1 command** | Separate shared OpenRC init checks from Alpine `apk` and Gentoo Portage checks, add `gentoo_openrc_service_commands` (`dbus` and `elogind` only), and detect merged-usr `/usr/bin/openrc` in `session.lua` | Develop |
| **0.95.0 command** | Detect Gentoo/OpenRC (`ID='gentoo'`), inspect Portage VDB ownership inside the target root, fall back to `libelogind` in build probes, and guard transactions and CLI actions | Develop |
| **0.94.6 command** | Include `/usr/lib64/pkgconfig` first in Grow `PKG_CONFIG_LIBDIR` for Gentoo multilib | Develop |
| **0.94.5 command** | Bootstrap selects Lua 5.5 and finds native pkg-config files on Gentoo multilib | Develop |
| **0.94.4 command** | Void next steps say to restart after enabling the desktop services (and any NetworkManager handover) before the first `tam-desktop`, since elogind's seat rules reach udev only at the next start (K87) | Develop |
| **0.94.3 command** | Void login prompt omits a field its os-release lacks, such as `BUILD_ID`, instead of showing a blank Build line (K87) | Develop |
| **0.94.2 command** | Handle nullable DMI vendor and product fields during guided Grow (K87) | Develop |
| **0.94.1 command** | Void NetworkManager handover prints D-Bus setup once and an undo that restores the exact dhcpcd and wpa_supplicant links found; stops on entries it cannot restore (K87) | Develop |
| **0.94.0 command** | Guided Grow installation, update, recovery, rollback, verification, and removal for Void (`void-runit`, XBPS and runit), including versioned Lua 5.5 and no systemd user reload in `session.lua`, preserving all XBPS ownership checks | Develop |
| **0.93.1 command** | Harden Void XBPS preflight and ownership checks: reject duplicate plist keys, confine XBPS metadata reads inside target root, require file lists for non-metapackages, and enforce Void guard on `transaction install --plan` | Develop |
| **0.93.0 command** | Void XBPS target preflight, plist ownership checks (files, conf_files, links, alternatives), and runit/libexec/font readiness | Develop |
| **0.92.0 command** | Detect and verify the optional native Chromium profile on Arch | Develop |
| **0.91.10 command** | Add `tam grow help` to read the installation help without a network | Develop |
| **0.91.9 command** | Print the steps that hand every connection to NetworkManager after an Alpine installation | Develop |
| **0.91.8 command** | Greet people after a console or SSH login, remember the last login, and replace Alpine's message of the day | Develop |
| **0.91.7 command** | Offer `hi`, `hello` and `start` in every login shell, as the login welcome promises | Develop |
| **0.91.6 command** | Find a newer cultivar when an earlier installation left its source clones | Develop |
| **0.91.5 command** | Show the Tamlinux welcome at the Alpine login prompt, and restore Alpine's text on uninstall | Develop |
| **0.91.4 command** | Guided installation on Alpine from the Internet source, `tam grow resume`, and cleanup of copies left by killed installations | Develop |
| **0.91.3 command** | Install, verify, roll back and uninstall on Alpine; `rollback` undoes an interrupted installation on either rootstock | Develop |
| **0.91.2 command** | Start Lua as `lua5.5` from shell commands in an Alpine cultivar | Develop |
| **0.91.1 command** | Build on Alpine, where `/bin` is separate from `/usr/bin` and Lua is `lua5.5` | Develop |
| **0.91.0 command** | Alpine apk dependencies, OpenRC readiness and native session API link checks | Develop |
| **0.90.4 command** | Fix `pack-media` `README-OFFLINE.txt` template (`repos/*.bundle`, `tam-moon` and `libtam` bootstrap steps) and synchronize `README` and `docs/install-help.txt` for all three Arch source paths | Run in Tamlinux 0.8.7 |
| **0.90.3 command** | Fix B9: when `/sys/module/nouveau/parameters/atomic` cannot be read without root, `tam look` and `tam grow preflight` inspect `/proc/cmdline` and `modprobe.d` and warn with accurate initramfs wording and remedy | Run in Tamlinux 0.8.7 |
| **0.90.2 command** | Build `libtam` and `tam-moon` with `MAKE_TIMER=` so the tam-idol 1.8.1 Make timer, which needs `ffi` and `bit`, does not stop Grow before `tam-moon` is staged | Tested in Tamlinux 0.8.6 |
| **0.90.1 command** | Pin the Lua 5.5 ports of `libtam` (`0.30.3`) and `tam-alot` (`0.166.4`) in `source-build.json` so Grow builds Tamlinux 0.8.6 at its dev heads | Develop |
| **0.90.0 command** | Wire `tam-moon` and `/usr/lib/lua/5.5/{ffi,bit}.so` into Grow (`manifest.lua`, `build.lua`, `sources.lua`, `chop.lua`, `grow/main.lua`), expose staged modules/binary to downstream builds, preserve backward compatibility for older cultivars without `tam-moon`, and preserve `ffi.so`/`bit.so` under `usr/lib/tamlinux/grow/lua` across stump-cut `tam chop` | Develop |
| **0.89.2 command** | Port Grow, `tam-upgrade`, `src/upgrade.c`, Makefiles, corpus tools, and tests from LuaJIT to Lua 5.5 (`LUA ?= lua`, `CORPUS_LUA` selects `tam-moon` when present); keep `luajit` alongside `lua` in Grow prerequisites until remaining consumers migrate | Develop |
| **0.89.1 command** | With `--build-user`, guided Grow reads the cultivar's package list as that user. Git refused to let root read the clones, so step 2 silently used the bud's built-in list. `tam grow deps` gains `--json`. |
| **0.89.0 command** | Add `--build-user` (`BUILD_USER=`) to guided Grow so root can run fetch, build and verify as an ordinary user via `runuser`; detect containers (Podman, Docker, `$container`) in `tam look` and Grow guide and fix misleading network, Snapper and host-hardware messages | Develop |
| **0.88.2 command** | Let Grow install, recover and chop in a container with no login service; keep the `loginctl` check under systemd or elogind | Develop |
| **0.88.1 command** | Detect Void during Grow and stop before the Arch package workflow | Develop |
| **0.88.0 command** | Add verbosity levels `0..3` (`-q`/`--quiet`, default `1`, `-v`/`--verbose`, `-vv`, `--verbosity 0..3`) with flushed phase milestones, periodic copy/verify progress, phase timings, integration file diffs, and per-file tracing to `tam grow apply` | Develop |
| **0.87.0 command** | Bear Swamp 0.8.5 (K80) hardware diagnostics in `tam look` and `tam grow preflight`/`guide` (storage, network, low RAM, Broadcom Wi-Fi, `forcedeth`, Apple SMC/`mbpfan`, `hid_apple`, dual-GPU, `nouveau.atomic`, GeForce 9400M) | Done (was Run in Tamlinux 0.8.5) |
| **0.86.0 command** | Searchable Go menu and topic help | Develop |
| **0.85.0 command** | Add `{{#each}}` list loops to the Guide template engine and rewrite `tam:paths` as a compact category-first index (title-as-link, category jump links; outcome/prerequisites stay on each path page). Deprecated blob variables still bound for custom templates; `source-build.json` pins `libtam 0.30.2` (`a5b61e1`, `f4969bf`) | Develop |
| **0.84.13 command** | Restore preserved `tam.*` LuaJIT modules into `usr/lib/tamlinux/grow/lua` during `tam chop` so re-growing a scion never collides with `usr/share/tamlinux/lua` | Develop |
| **0.84.12 command** | P35 review fixes: Grow source snapshots check out through a private index, so building no longer rewrites the source clones' own index; `tam look` CPU feature tables corrected to the real CPUID bits (fixes missing `lm`, `rdtscp`, `pdpe1gb` and false `tbm`) and named as in `/proc/cpuinfo`; non-x86 hosts report cores and caches; drop stale `libcpuid` from `source-build.json` | Develop |
| **0.84.11 command** | Harden `tam chop` for Mac connectivity/hardware preservation (`b43-firmware`, `broadcom-wl*`, `mbpfan*`, `dkms`, headers, `zram-generator`), preserve `luajit` and `usr/share/tamlinux/lua` when keeping `/usr/bin/tam`, and add `brightnessctl`, `pipewire-pulse`, `pipewire-alsa` to `grow/arch-packages` (K78 / 0.8.3) | Develop |
| **0.84.10 command** | P35 step 6: `tam look` CPU probing rewritten with GCC `<cpuid.h>`, sysfs cache sizes and `/proc/cpuinfo` core counts; drop `libcpuid`. The codename field now carries the brand string, so `tam look` output changes there | Develop |
| **0.84.9 command** | P35 step 5: drop `libxkbcommon` from Grow preflight and `arch-packages`; tam-hide now uses libtam-keymap (tam-pane test use retires with D308) | Develop |
| **0.84.8 command** | P35 step 4: drop `wayland-protocols` from Grow preflight and `arch-packages`; tam-hide, tam-twig and tam-pane vendor their protocol XMLs | Develop |
| **0.84.7 command** | P35 step 3: drop `libdrm` from Grow preflight and `arch-packages`; libtam and tam-pane now use the linux-api-headers `<drm/...>` headers | Develop |
| **0.84.6 command** | P35 step 2: Grow source snapshots use `git checkout` into the work-tree instead of `git archive` plus bsdtar; drop `libarchive` | Develop |
| **0.84.5 command** | P35 step 1: drop `json-c` from Grow preflight and `arch-packages` (no code uses it) | Develop |
| **0.84.4 command** | Allow `usr/share/tamlinux/lua` in `manifest.lua` placements and search cultivar `share/tamlinux/lua` in `grow/main.lua` | Develop |
| **0.84.3 command** | Stage `libtam` `share/tamlinux/lua/` modules into the cultivar payload in `build.lua` so installed Grow and session tools find `tam.*` on bare rootstocks | Develop |
| **0.84.2 command** | Add `repos/libtam/lua/?.lua` to Grow `build.lua` `LUA_PATH` so component builds resolve `tam.*` modules on bare rootstocks | Develop |
| **0.84.1 command** | Export `LUA_PATH` from cached `libtam` in Grow `build.lua` for bare-rootstock builds, fix `tam look --json` CPU field parsing and error deduplication in `guide.lua` | Develop |
| **0.84.0 command** | Add guided Make installation (`tam grow guide`, bare-rootstock `make`/`make install`, static LuaJIT module staging, and Volume 0-only essential Grow option) (TCK39.2) | Develop |
| **0.83.0 command** | Add Grow source acquisition, verification, offline media packing, and transient local idol serving (TCK39.1) | Develop |
| **0.82.0 command** | Protect the 0.7.27 recovery anchor across upgrades | Develop |
| **0.81.0 command** | Add HTML template system (`templates/*.html`) for generated Guide views with `{{ placeholder }}` interpolation, per-category path slots, and `$TAM_TEMPLATES_DIR` override | Develop |
| **0.80.4 command** | Grow accepts the LuaJIT session owner from tam-twig 0.4.16 and later, and the Python one from older pins | Develop |
| **0.80.3 command** | Grow selects compositor dependencies using the tam-pane pin and preserves wlroots checks for older stages | Develop |
| **0.80.2 command** | Grow maps LuaJIT commands' relative `share/tamlinux` paths, installs libtam's kms, keymap, tam-session and wire libraries (build cache v4), and pins tam-alot 905b44a for Tamlinux 0.7.25 | Develop |
| **0.80.1 command** | Remove all Python scripts and probes from tam-bud; Grow runs solely on LuaJIT and refuses pre-Lua cultivar rebuilds | Develop |
| **0.80.0 command** | Grow places the graphical session from whichever component installs it (tam-twig after D303), keeping older tam-stem pins buildable | Develop |
| **0.79.8 command** | Grow declares plain JetBrains Mono and Symbols Nerd Font Mono instead of the full Nerd Font | Develop |
| **0.79.7 command** | Prefer `~/.local/share/doc/tamlinux/knowledge` over packaged corpus | Develop |
| **0.79.6 command** | Port Grow to LuaJIT and fix staging of the native desktop battery | Develop |
| **0.79.5 command** | Respect `ConditionPathExists=` in `grow verify` `unit_problems()` for optional rootstock user units | Develop |
| **0.79.4 command** | Place component user units (such as `tam-ring-polkit.service`) in `/usr/lib/systemd/user` with their `WantedBy` drop-ins; `grow verify` checks unit placement and programs | Develop |
| **0.79.3 command** | Check disk path lengths before using device identities | Develop |
| **0.79.2 command** | Use `--plan`, `--live-recovery`, and `-B` for live-root Grow transactions | Develop |
| **0.79.1 command** | Declare `luajit` as a Grow build prerequisite | Develop |
| **0.79.0 command** | Add `tam chop` stump-cut command for bare Arch rootstock resets | Develop |
| **0.78.3 command** | Verify the native terminal without Foot | Develop |
| **0.78.2 command** | Install only active Grow modules and advertise the Arch rootstock | Develop |
| **0.78.1 command** | Share the bootstrap and corpus validation pin | Develop |
| **0.78.0 command** | Use retained libtam HTML layout for all reader output | Develop |
| **0.77.0 command** | Prototype retained HTML layout in the terminal pager | Done |
| **0.76.7 command** | Share reader URI helpers and pinned source snapshots | Done |
| **0.76.6 command** | Verify staged Twig clipboard and retire its Arch package prerequisite for Twig deliveries | Done |
| **0.76.5 command** | Resolve tam-twig and historical tam-dock pins | Done |
| **0.76.4 command** | Declare and verify `wl-clipboard` (`wl-copy`, `wl-paste`) as a runtime prerequisite | Done |
| **0.76.3 command** | Install the Guide knowledge corpus under `/usr/share/doc/tamlinux/knowledge` and stage `libtam-dbus` in `grow/build.py` | Done |
| **0.76.2 command** | Retire the legacy compositor payload from native grow | Done |
| **0.76.1 command** | Drop Hyprland build-delivery prerequisites for Northern Torch | Done |
| **0.76.0 command** | Consolidate `tam wipe` (C rewrite), `tam grow` (default install + `--cultivar`), `tam look` (`tam-hardware` + `tam inspect`), `tam hi`, and `tam start` into `tam` and remove standalone binaries | Done |
| **0.147.2 corpus** | Native dock layout lesson replaces the legacy plugin exercise | Develop |
| **0.147.1 corpus** | Volume 0 and the full Guide build from separate sources | Done (released in Tamlinux 0.7.27) |
| **0.147.3 corpus** | Finish glossary audit fixes: title expansions and first-mention checks | Done (2026-12-02) | Finish glossary audit fixes: title expansions and first-mention checks |
| **0.147.4 corpus** | Name tam-pane as Tamlinux's Wayland compositor and declare cross-volume links | Done (2026-12-03) | Name tam-pane as Tamlinux's Wayland compositor and declare cross-volume links |
| **0.148.8 corpus** | Update Guide and tooling | Done (2026-12-04) | Update Guide and tooling |
| **0.148.9 corpus** | Update Guide and tooling | Done (2026-12-04) | Update Guide and tooling |
| **0.148.10 corpus** | Update Guide and tooling | Done (2026-12-04) | Update Guide and tooling |
| **0.148.11 corpus** | Update Guide and tooling | Done (2026-12-04) | Update Guide and tooling |
| **0.148.13 corpus** | Complete six Learner sections | Develop | Guide build coverage |
| **0.148.12 corpus** | Update Guide and tooling | Done (2026-12-04) | Update Guide and tooling |
| **0.149.0 corpus** | Complete | Done (2026-12-04) | Complete |
| **0.150.0 corpus** | Fix | Done (2026-12-04) | Fix |
| **0.151.0 corpus** | Migrate | Done (2026-12-04) | Migrate |
| **0.152.0 corpus** | P02 M1 glossary title expansions and allowlist | Done (2026-12-04) |
| **0.152.4 corpus** | Point the tam-pane binding source at tam-twig, which owns the graphical session since D303 | Develop |
| **0.152.3 corpus** | Declare desktop/graphics in volume1-pages.tsv, add level meta lint, and support standalone Volume 1 indexing | Done (2026-12-06) |
| **0.166.1 corpus** | Select the internet source by name in the container trial | Develop |
| **0.166.0 corpus** | Try Tamlinux in a Podman container from Volume 0 or plain text (TCK39.4) | Develop |
| **0.165.1 corpus** | Document the verified Void glibc bootstrap and the current Grow readiness check | Develop |
| **0.165.0 corpus** | Volume 0 essential Guide and `docs/install-help.txt` coverage for all 11 Bear Swamp 0.8.5 installation blockers | Done (was Run in Tamlinux 0.8.5) |
| **0.164.0 corpus** | Welcome and interactive tour | Develop |
| **0.163.1 corpus** | Document guided `make` / `make install` workflow in Volume 0 and synchronized `docs/install-help.txt` | Develop |
| **0.163.0 corpus** | Document bootstrap prerequisites and Internet, local-link, and offline media verification | Develop |
| **0.162.0 corpus** | Essential offline help for installation blockers | Develop |
| **0.161.2 corpus** | Update Guide links for Grow recovery | Develop |
| **0.161.1 corpus** | Combined corpus version for Tamlinux 0.7.26: single-volume cross-volume words and the Background knowledge page style, matching tam-alot 0.161.1 | Develop |
| **0.160.1 corpus** | Wordsmithed about page in knowledge corpus | Done (2026-12-08) | Wordsmithed about page in knowledge corpus |
| **0.166.2 corpus** | Added ascii art to welcome page | Done (2026-12-17) | Added ascii art to welcome page |
| **0.166.3 corpus** | More wordsmithing of welcome page | Done (2026-12-17) | More wordsmithing of welcome page |
| **0.181.0 corpus** | Ta toolkit (P10/PH08 second slice, tam-alot W82): new Volume 1 `tamlinux/development/tam-atom.html` ladder covering the seven layers in one static archive, thirteen bound Wayland globals with version caps, parent-owned widgets, layout, damage-only drawing, own TrueType text, quantities recomputed and measured at tam-atom 0.6.4, failure catalog and trade-offs, learner example compiled and run as printed; development hub row, glossary Learn-more link and two `neutral-keep` manifest rows in tam-alot; no Volume 0 page changed | Develop |
| **0.182.0 corpus** | tam-last terminal (P10/PH08 third slice, tam-alot W83): new Volume 1 `tamlinux/development/tam-last.html` ladder covering own Wayland wire, ten bound Wayland globals with version caps, seven compiled layouts and key encoding including the kitty keyboard protocol, own TrueType text (glyf outlines only), the pty path, INI configuration, server mode with shared font cache and the OSC 7777 footer row, quantities recomputed at tam-last 0.3.21 and measured headless under tam-pane (six windows mapped, exit statuses propagated, footer row reserved and released), failure catalog and trade-offs; development hub row and two `neutral-keep` manifest rows in tam-alot; no Volume 0 page changed | Develop |
| **0.183.0 corpus** | Lua scripting surface (P10/PH08 fourth slice, tam-alot W85): new Volume 1 `tamlinux/development/lua.html` ladder covering the interpreters on this workstation (stock Lua 5.5.1, Lua 5.4.9, LuaJIT 2.1, tam-moon 0.8.0), the module standard (inert imports, entry-point `package.path`, `-E` for privileged entry points), the seven shared `tam.*` modules (two pure Lua, five needing `bit`/`ffi`, measured per runner), and tam-pane's sandboxed Lua 5.5 configuration surface (`tp` table, safe libraries only, config/callback budgets, 64 MiB allocator cap, staged commit-or-discard), with quantities measured on bosgame-tamlinux (2026-12-21) and the stale LuaJIT-header disagreement named; development hub row, a pointer row on `programming/lua.html`, and two `neutral-keep` manifest rows in tam-alot; no Volume 0 page changed | Develop |
| **0.184.0 corpus** | Plugin API (P10/PH08 fifth slice, tam-alot W86): new Volume 1 `tamlinux/development/plugin-api.html` ladder covering the fifteen default dock widget ids and their native builders in tam-dock, helper resolution order, per-widget settings, closed-environment helper jobs, and the shell-host manifest registry measured as validating Lua plugins nothing in the session path loads yet, with quantities measured at tam-twig 0.4.32 on bosgame-tamlinux (2026-12-21); development hub row, pointer row on `plugins.html`, Plugin glossary entry corrected, and two `neutral-keep` manifest rows in tam-alot; no Volume 0 page changed | Develop |
| **0.185.0 corpus** | Building and debugging Tamlinux (P10/PH08 sixth and last slice, tam-alot W87): new Volume 1 `tamlinux/development/building-debugging.html` ladder covering the two install roads (explicit PREFIX/DESTDIR noninteractive install versus guided Grow by variable origin), the /usr/local refusal, the clean-tree gate and its index-only follow-up commit, the Develop loop dry run, journal reading with _COMM filtering, and landing a patch; quantities measured at tam-bud cb85561 on bosgame-tamlinux (2026-12-21); development hub row and three `neutral-keep` manifest rows in tam-alot; no Volume 0 page changed | Develop |
| **0.185.1 corpus** | Non-author review of the keybindings and configuration reference (P09/PH07 third slice, tam-alot W75) by a fresh Muse Code session (tam-alot W88): the shipped-defaults checker rerun clean at tam-twig `94e737d` (defaults unchanged since `844b0d2`), every printed command rerun, and one correction — `bind_list_set` replacement also keys on press-or-release, so the hotkeys page now says a release binding replaces only the packaged release binding; subject to Fred acceptance | Develop |
| **0.185.2 corpus** | Non-author reviews of W76, W77, W79-W83 and W85-W87 (tam-alot W89), with their corrections, then a correction pass against the running desktop: notifications and on-screen display marked as not working, unbound shortcuts and missing `tam-hyprland-*` commands removed, display mirroring and the touchpad switch marked unavailable | Done (2026-12-21), subject to Fred acceptance |
| **0.185.4 corpus** | Notifications and the on-screen display work in tam-dock 0.4.35 (tam-alot W91): the Everyday desktop tasks hub and navigation rows no longer say notifications are missing (0.185.3 changed only Volume 1) | Done (2026-12-22) |
| **0.190.0 corpus** | Updated desktop terminology in The Tamlinux Desktop hub and glossary letter hubs (display, desktop, workspace, dock, window, backdrop, and tag 1–9) | Develop |
| **0.189.3 corpus** | The page on installing from an image explains how to replace one system | Develop |
| **0.189.2 corpus** | The page on installing from an image explains `--encrypt` and the passphrase | Develop |
| **0.189.1 corpus** | Rollback, resume and uninstall take --apply | Develop |
| **0.189.0 corpus** | New Guide page, Installing from an image | Develop |
| **0.188.3 corpus** | Faster Guide builds (W120): a one-page build takes about 2.4 seconds instead of 12, an unchanged one under a second, and an install writes only the files that changed; no page changed (0.186.0-0.188.2 changed only Volume 1) | Done (2026-12-23) |
| **0.180.0 corpus** | tam-pane architecture (P10/PH08 first slice, tam-alot W81): new Volume 1 `tamlinux/development/tam-pane.html` ladder covering explicit backend selection, native Wayland protocol groups and fail-closed access policy, tag/slot/scene state, input and output paths, measured quantities at tam-pane 0.8.47, failure catalog and trade-offs; development hub row and one `neutral-keep` manifest row in tam-alot; no Volume 0 page changed | Develop |
| **0.179.0 corpus** | Troubleshooting keyed to messages (P09/PH07 eighth and last slice, tam-alot W80): new Volume 0 `tamlinux/troubleshooting.html` quoting exact `tam check`, `tam man`, and `tam-pane` journal/startup messages with causes, separating checks, and fixes owned by their pages; Grow and upgrade messages summarised with links; Tamlinux hub row and `neutral-keep` manifest rows for its Volume 1 links | Develop |
| **0.178.0 corpus** | First-week path (P09/PH07 seventh slice, tam-alot W79): new Volume 1 `paths/first-week.html` linear path from first login to daily use (desktop model, files, network, backup, help and reporting, dated known limits), linking existing pages only with tester/recipient branches; no Volume 0 page changed | Develop |
| **0.177.1 corpus** | W78 review corrections (tam-alot W78; pass with corrections): hub keyboard row command pairing, notifications row planned-delivery wording, intro shortcut/command claim | Develop |
| **0.177.0 corpus** | Everyday workflows (P09/PH07 sixth slice, tam-alot W78): Volume 0 `desktop/tasks/index.html` hub gains an at-a-glance table (default shortcut, owning command, read-only check per task); Volume 1 everyday-desktop path gains the matching expert section | Develop |
| **0.176.0 corpus** | Upgrade and rollback (P09/PH07 fifth slice, tam-alot W77): new Volume 0 `tamlinux/upgrade.html` ladder separating cultivar/component/command/corpus versions, the Development/Test/Run/Release stages, `tam upgrade`/`tam switch` semantics from `bin/tam-upgrade` at `30f0237`, and the offline command-generation rollback from Grow scion rollback | Develop |
| **0.175.0 corpus** | Tam command family reference (P09/PH07 fourth slice, tam-alot W76): Volume 0 `help/tam.html` expert gains the checked subcommand, option, environment, and exit-code reference; learner version sandbox and host-report list corrected | Develop |
| **0.174.1 corpus** | Offline Gentoo OpenRC help (`docs/install-help.txt` topic 8) and Volume 0 `install.html` updates (bootstrap pointer and corrected rootstock gates matching `ab586e8`); `tests/grow/test_help.lua` covers 10 topics and Gentoo queries | Develop |
| **0.174.0 corpus** | Keybindings and configuration reference (P09/PH07 third slice, tam-alot W75): Volume 0 hotkeys expert gains a mechanically checked chord reference, load order and reset; Volume 1 config expert gains locations, publish-once defaults and settings-recovery; new `tools/check-keybinding-reference.lua` with unit tests | Develop |
| **0.173.0 corpus** | Tags, workspaces and monitor sets (P09/PH07 second slice, tam-alot W74): Volume 1 workspaces page gains monitor-set novice/learner teaching and a measured expert desktop reading at tam-pane `b2214e4`; no tam-bud page changed; accepted by Fred 2026-12-21 | Develop |
| **0.172.1 corpus** | W73 non-author review corrections: measured-block spacing, uninstall/lifecycle attributions, conditional anchor retention, split live-recovery mechanisms, Alpine/Void gate scope, learner status promise qualified | Develop |
| **0.172.0 corpus** | Install deepened (P09/PH07 first slice, W73): learner and expert depth on verification and recovery from a failed or interrupted install, sourced from Grow at `c259d25`; blocker pages link back | Develop |
| **0.166.8 corpus** | Void help topic 7: restart before the first desktop, with the `cannot take GPU` symptom (K87) | Develop |
| **0.166.7 corpus** | Void help: stale route after a network switch, network group left by the undo, and missing Wi-Fi regulatory database (K87) | Develop |
| **0.166.6 corpus** | Correct Void bootstrap dependencies, pinned source selection, and verification instructions (K87) | Develop |
| **0.166.5 corpus** | Volume 0 install page sends Void readers to `tam grow help void` instead of the retired readiness stop (K87) |
| **0.166.4 corpus** | Synchronize Volume 0 source-path instructions (`install.html`, `no-network.html`) with 0.8.6 bare-Arch `tam-moon`/`libtam` bootstrap, `repos/*.bundle`, and required `--media`/`--repos` flags | Test in Tamlinux 0.8.7 |

## How a milestone is done

A milestone is done when its acceptance checks in the phase plan pass and
Fred has tried the build. When a milestone changes the program, bump
`VERSION`, update the phase plan's status, and update this roadmap in the
same change.
