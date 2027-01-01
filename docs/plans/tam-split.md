# Splitting `tam` into separate programs by job

**Plan status:** Completed
**Reviewed:** 2027-01-01
**Scope:** Design for splitting `tam-bud`'s single `tam` binary into four binaries (`tam`, `tam-go`, `tam-grow`, `tam-wipe`) inside `tam-bud` with no new repository (Tamlinux 0.9 M18 / K106, NB34–NB39).
**Authority:** Design-only slice NB34; three design decisions (Q1–Q3) settled by the developer on 2026-12-31. Approved for implementation by the developer on 2026-12-31 (NB35; [W167](../../work/W167-approve-tam-split)).
**Next action:** Complete on `dev` (NB36 `7e2ebeb`, NB37 `7d44bbf`, NB38 `ee17fc4`, NB39 `W174`). Developer daily-use trial remains in NB41 (after NB40).

## Goal

Give installing/updating, launching programs, reading help, and erasing drives clear owner programs inside `tam-bud` without creating a new repository:

1. Every job has one named owner program, or a recorded reason to stay together.
2. The program that shows help (`tam`) links **no drive-erasing code** (`src/wipe.c`) and no installer, updater, or launcher code.
3. Every `tam` command that worked in Tamlinux 0.8.12 (`tam-bud` `7e5f59c0c7ff22867720ec2104a33d71c7c5e5f4`, `VERSION` `0.113.2`) keeps working with the same CLI surface.

## Background

Before command `0.76.0`, `tam-grow`, `tam-wipe`, `tam-start`, `hi`, and `tam-hardware` were separate programs. Command `0.76.0` consolidated them into one C binary (`tam`) built from all 41 `.c` files in `Makefile` `SRC`, while keeping `bin/tam-upgrade` (pure Lua 5.5 recovery helper) and `grow/main.lua` (Lua 5.5 rootstock engine) as invoked helpers.

That consolidation made `tam` carry `src/wipe.c` (3,074 lines of firmware drive sanitization), `src/install.c` (1,775 lines), `src/look_hw.c` (1,304 lines), `src/upgrade.c` (340 lines), and `src/start_cmd.c` + `src/start/*.c` (1,363 lines) inside the same executable that displays help and reads the Guide.

Comparing `tam-bud` at Tamlinux 0.8.12 (`7e5f59c`) against current `dev` (`0.124.8`):

- `src/tam.c`, `src/install.c`, `src/look_hw.c`, `src/wipe.c`, `src/start_cmd.c`, `src/start/*.c`, and `src/pager*.c` are unchanged.
- Only `src/upgrade.c` (added `tam grow size` help text and `~/.local/bin` lookup in `tam run`) and `bin/tam-upgrade` (`lua5.5` shebang) changed.

## Settled decisions (2026-12-31)

- **Bare-rootstock `install-bud` layout (Q1):** `install-bud` installs all four static binaries (`/usr/bin/tam`, `/usr/bin/tam-go`, `/usr/bin/tam-grow`, `/usr/bin/tam-wipe`) plus `/usr/share/doc/tamlinux/`, still with zero `/usr/lib/libtam*`. Every `tam` command works identically on a bare rootstock and on a full install. NB36 updates `ROADMAP.md` ("Decided") and `tests/test_bud_lifecycle.lua` accordingly (with `tam-go` joining `install-bud` in NB37).
- **System inspection ownership (Q2):** `look`, `inspect`, `check`, and `where` stay inside `tam-grow` (four binaries total, no fifth `tam-look`). `look`/`inspect`/`check` already share `src/install.c` + `src/look_hw.c` and feed `grow guide`, and `where` reads `/var/lib/tamlinux/active.json` owned by Grow.
- **Interrupted-update guard (Q3):** `tam` keeps `tam_install_guard("tam")` active on read-only help commands during an interrupted update (skipping it only when forwarding `grow` or `rollback` to `tam-grow`). This preserves exact 0.8.12 behavior verified by `tests/run_parts/part1_cli.lua`.

## Proposed architecture

All four binaries live in `tam-bud` and link against `libtam` (only `tam` links `libtam-render`, `zlib`, and `ncursesw`/`tinfo`). No new repository is created.

| Job | Owner binary | Installed path | Linked libraries | Reason for grouping |
| --- | --- | --- | --- | --- |
| Help, Guide and documentation reading (plus thin `execv` dispatcher) | `tam` | `$(BINDIR)/tam` (plus `bin/tam-man`, `bin/tam-info`, `bin/tam-tldr`, `bin/tam-archwiki`) | `libtam`, `libtam-render`, `zlib`, `ncursesw`/`tinfo` | Keeps all offline reading and `tam <cmd>` backward compatibility in one program with zero drive-erasing or install/upgrade code. |
| Program launching (`go`, `start`, `run`) | `tam-go` | `$(BINDIR)/tam-go` | `libtam` | Interactive activity menu (`go`/`start`) and direct command launcher (`run`) share the single job of finding and running installed programs. |
| Installing, updating and system inspection (`grow`, `install`, `chop`, `rollback`, `uninstall`, `upgrade`, `switch`, `look`, `inspect`, `check`, `where`) | `tam-grow` | `$(BINDIR)/tam-grow` (invokes `bin/tam-upgrade` and `grow/main.lua`) | `libtam` | Keeps `bin/tam-upgrade` as the standalone pure-Lua 5.5 recovery helper (`TAM_UPGRADE_RECOVERY_HELPER`), keeps `grow/main.lua` as the rootstock install engine, and keeps `look`/`inspect`/`check`/`where` with the installer that owns their state and uses their output. |
| Firmware drive sanitization (`wipe`) | `tam-wipe` | `$(BINDIR)/tam-wipe` (reads `$(WIPEDIR)/profiles.json`) | `libtam` | `src/wipe.c` is already completely standalone; isolating it keeps all destructive disk-erasing code out of `tam`, `tam-go`, and `tam-grow`. |

For non-help commands, `tam` locates the sibling binary beside `/proc/self/exe` (falling back to `build/` during source-tree runs) and calls `execv()` with the original subcommand arguments. `tam` itself contains no code that installs, launches menu activities, or erases a drive.

## Source partition (accounts for all 41 existing `.c` files)

### `HELP_SRC` (`tam` — zero wipe, install, upgrade, or launcher code)

- `src/tam.c` (help, docs dispatch, and thin `execv` forwarding; `cmd_where` moved out to `src/where.c`)
- `src/identity.c` (shared; see decoupling below)
- `src/documentation.c`
- `src/doc_avail.c` (shared; extracted in NB37)
- `src/corpus.c` (remove unused `#include "upgrade.h"` and `#include "install.h"`)
- `src/views.c` (remove unused `#include "upgrade.h"` and `#include "install.h"`)
- `src/template.c`, `src/address.c`, `src/html.c`, `src/html_scan.c`, `src/render.c`, `src/sandbox.c`, `src/display.c`
- `src/pager.c`, `src/pager_draw.c`, `src/pager_input.c`, `src/pager_links.c`, `src/pager_nav.c`, `src/pager_search.c`, `src/pager_screen.c`
- `src/external.c`, `src/terminal.c`, `src/man.c`, `src/index.c`, `src/depth.c`, `src/fold.c`, `src/ask.c`, `src/info.c`, `src/discovery.c`, `src/tldr.c`, `src/archwiki.c`

Explicitly **excluded** from `HELP_SRC`: `src/wipe.c`, `src/wipe_main.c`, `src/install.c`, `src/look_hw.c`, `src/upgrade.c`, `src/grow_main.c`, `src/where.c`, `src/start_cmd.c`, `src/start/*.c`, `src/run_cmd.c`, `src/go_main.c`.

### `GO_SRC` (`tam-go`)

- `src/go_main.c` *(new thin `main()` handling `go`, `start`, `run`, `--help`)*
- `src/start_cmd.c`, `src/start/frame.c`, `src/start/input.c`, `src/start/menu.c`, `src/start/run.c`, `src/start/screen.c`, `src/start/util.c`
- `src/run_cmd.c` *(moved from `src/upgrade.c` `tam_cmd_run()`)*
- `src/doc_avail.c` *(extracted lightweight `info`/`tldr` availability helper; see decoupling below)*

### `GROW_SRC` (`tam-grow`)

- `src/grow_main.c` *(new thin `main()` dispatching `grow`, `install`, `chop`, `rollback`, `uninstall`, `upgrade`, `switch`, `look`, `inspect`, `check`, `where`, `--help`)*
- `src/upgrade.c` *(minus `tam_cmd_run()`)*
- `src/install.c`
- `src/look_hw.c`
- `src/where.c` *(moved from `src/tam.c` `cmd_where()`)*
- `src/identity.c` *(shared; receives `tam_find_knowledge_root()` or paired with `src/kroot.c`)*

### `WIPE_SRC` (`tam-wipe`)

- `src/wipe_main.c` *(new thin `main()` calling `tam_cmd_wipe()`)*
- `src/wipe.c`

## Required decoupling & repository invariants

1. **`tam_find_knowledge_root()` (used by `src/upgrade.c`):** currently defined in `src/corpus.c:83` alongside corpus/pager code. Move it into `src/identity.c` (or a small shared `src/kroot.c`) so `tam-grow` never links `corpus.c`, `render.c`, or `pager*.c`.
2. **`tam_documentation_available()` (used by `src/start_cmd.c:102-105`):** currently defined in `src/documentation.c`, which includes `tldr.h` and `archwiki.h`. Extract the lightweight `info`/`tldr` availability check (and its two root-lookup helpers) into `src/doc_avail.c` so `tam-go` never links `tldr.c`, `archwiki.c`, or `libtam-render`.
3. **Unused includes:** `src/corpus.c:15-16` and `src/views.c:14-15` both `#include "upgrade.h"` and `#include "install.h"` without referencing any symbol from them. Remove those dead includes in NB38.
4. **Layout unlink list:** `grow/lua/tam_grow/layout.lua:572` currently unlinks `{ "tam-nut", "hi", "start", "tam-start", "tam-hardware", "tam-wipe", "tam-grow" }` during staging. NB36 must remove `"tam-wipe"` and `"tam-grow"` from that list (and leave `"tam-go"` absent from it).
5. **Bootstrap packaging:** `src/build_bud.lua`, `Makefile` (`install-bud` / `uninstall-bud` / `INSTALL_FULL_LAYOUT` / `uninstall`), `ROADMAP.md` ("Decided"), and `tests/test_bud_lifecycle.lua` must match the four-binary layout (Q1).

## Complete 0.8.12 command ownership table

Baseline verified from `tamlinux` `v0.8.12:components.lock`: `tam-bud` `7e5f59c0c7ff22867720ec2104a33d71c7c5e5f4` (`VERSION` `0.113.2`). Every dispatch branch in `7e5f59c:src/tam.c` is listed below.

| # | 0.8.12 invocation / alias | Owner binary | 0.8.12 implementation | Notes |
| --- | --- | --- | --- | --- |
| 1 | *(no arguments)* | `tam` | `src/tam.c` `print_tam_help(HELP_STANDARD)` | Standard help overview |
| 2 | `--help`, `-h`, `help` | `tam` | `src/tam.c` `print_tam_help()` | Optional `--terse` or `--verbose` |
| 3 | `help [TOPIC]` | `tam` | `src/tam.c` `help_topic()` | Built-in examples, exact topic page, or search fallback |
| 4 | `--terse` (`[--help\|-h\|help]`) | `tam` | `src/tam.c` `print_tam_help(HELP_TERSE)` | Compact help |
| 5 | `--verbose` (`[--help\|-h\|help]`) | `tam` | `src/tam.c` `print_tam_help(HELP_VERBOSE)` | Full command/option reference |
| 6 | `--version`, `-v`, `-V` | `tam` | `src/tam.c` `print_version()`, `src/identity.c` | Command, corpus, libtam, cultivar metadata |
| 7 | `show [PAGE\|-] [--pipe\|-p] [--level L]` | `tam` | `src/tam.c`, `src/corpus.c`, `src/pager*.c` | Offline Guide, stdin HTML, address URIs |
| 8 | `welcome`, `hello`, `hi` (`[--pipe\|-p]`) | `tam` | `src/tam.c`, `src/corpus.c` | Welcome page + `welcome_seen` state |
| 9 | `search [--json\|--pipe\|-p] [--] TERM...` | `tam` | `src/tam.c`, `src/index.c`, `src/views.c` | Offline Guide search |
| 10 | `explain`, `whatis` (`[TOPIC\|-] [--level L] [--pipe\|-p] [--terse] [--verbose\|-v]`) | `tam` | `src/tam.c`, `src/index.c`, `src/views.c` | Concept/topic guide and catalog |
| 11 | `man [SECTION] PAGE [--pipe]` | `tam` | `src/man.c` (+ `bin/tam-man`) | Manual page viewer |
| 12 | `info [MANUAL [NODE]] [--pipe]` | `tam` | `src/info.c` (+ `bin/tam-info`) | GNU Info viewer |
| 13 | `tldr [COMMAND...] [--platform OS] [--pipe]` | `tam` | `src/tldr.c` (+ `bin/tam-tldr`) | tldr viewer |
| 14 | `archwiki [PAGE...] [--list] [--search KEYWORD] [--pipe]` | `tam` | `src/archwiki.c` (+ `bin/tam-archwiki`) | Offline Arch Wiki viewer |
| 15 | `ask [--json] [--model M] [--server URL] QUESTION` | `tam` | `src/ask.c` | Local AI query against corpus |
| 16 | `go`, `start` (`[--list\|--check\|--version\|-V\|--help\|-h]`) | `tam-go` | `src/start_cmd.c`, `src/start/*.c` | Searchable activity menu (`data/start/menu.json`) |
| 17 | `run COMMAND [ARGS...]` | `tam-go` | `src/upgrade.c` → `src/run_cmd.c` | Launches cultivar command (`0.124.0` checks `~/.local/bin` first for non-root) |
| 18 | `grow [--cultivar C] [SUBCMD] [OPTS]` | `tam-grow` | `src/upgrade.c` → `grow/main.lua` | 0.8.12 subcommands: `grow`, `guide`, `check`, `deps`, `build`, `delivery`, `apply`, `resume`, `rollback`, `uninstall`, `verify`, `status`, `fetch`, `check-sources`, `pack-media`, `serve`, `help` (`0.120.0` adds `size`) |
| 19 | `install [check\|preflight\|plan\|deps\|build\|delivery\|apply\|install\|verify\|rollback\|status\|--help]` | `tam-grow` | `src/install.c` | Alias forwarding to `tam grow` |
| 20 | `chop [OPTS]` | `tam-grow` | `src/upgrade.c` → `grow/main.lua chop` | Stump cut to bare rootstock |
| 21 | `rollback [--apply] [--digest HASH] [--root DIR]` | `tam-grow` | `src/upgrade.c` → `grow/main.lua rollback` | Scion rollback |
| 22 | `uninstall [--self] [--root DIR]` | `tam-grow` | `src/upgrade.c` | Remove `tam-bud` when no scion is active |
| 23 | `upgrade [--check\|--apply] [--channel STAGE] [--json]` | `tam-grow` | `src/upgrade.c` → `bin/tam-upgrade` | Source-stage upgrade |
| 24 | `switch STAGE [--version X.Y.Z --corpus-version A.B.C]` | `tam-grow` | `src/upgrade.c` → `bin/tam-upgrade` | Source-stage switch |
| 25 | `look [--json\|--check [ID]\|--terse\|--pipe]` | `tam-grow` | `src/install.c`, `src/look_hw.c` | Host, hardware and health inspection |
| 26 | `inspect [--json\|--check [ID]\|--terse\|--pipe]` | `tam-grow` | `src/install.c`, `src/look_hw.c` | Alias for `look` with `tam inspect` label |
| 27 | `check [ID] [--json\|--terse\|--pipe]` | `tam-grow` | `src/install.c`, `src/look_hw.c` | Check Contract evaluation |
| 28 | `where PATH` | `tam-grow` | `src/tam.c` → `src/where.c` | Cultivar or native package ownership |
| 29 | `wipe [--list \| --review RUN_DIR \| --help]` | `tam-wipe` | `src/wipe.c` | Firmware drive Purge (`bin/wipe-profiles.json`) |

## Baseline parity fixtures (captured in NB34)

- Script: `tests/test_0_8_12_parity.lua` (`--capture [TAM_BIN]` to record; `[TAM_BIN]` to compare).
- Fixtures: `tests/fixtures/0.8.12-commands/` (64 safe, non-mutating cases captured from `tam-bud` `7e5f59c` linked against `libtam` `0.30.3` / `80e9fd0e86d216493242403024ed9e56ced6110a`, run in isolated temporary `HOME`/`XDG_*`/`TAM_STATE_DIR` directories against `tests/fixtures/guide`).
- Ephemeral fields (version numbers, build IDs, corpus/cultivar headers, host-dependent installed counts, and host storage device names in `wipe --list`) are normalized; no host-specific identifiers are stored in the fixtures.

## Implementation slices (NB36–NB39)

### NB36 — Installer, updater and `tam-wipe` (`tam-grow`, `tam-wipe`)
- **Claim:** `src/grow_main.c`, `src/wipe_main.c`, `src/where.c`, `src/identity.c` (or `src/kroot.c`), `src/upgrade.c`, `src/install.c`, `src/look_hw.c`, `src/wipe.c`, `src/build_bud.lua`, `grow/lua/tam_grow/layout.lua`, `Makefile`, `tests/`, `VERSION`, `ROADMAP.md`, `work/`.
- **Version:** next `tam` command version (minor bump).
- **Work:** extract `tam_find_knowledge_root()` into `src/identity.c` (or `src/kroot.c`) and `cmd_where()` into `src/where.c`; build `tam-grow` and `tam-wipe` as separate binaries linking `libtam` only; remove `"tam-wipe"` and `"tam-grow"` from `grow/lua/tam_grow/layout.lua:572`; include `tam-grow` and `tam-wipe` in `src/build_bud.lua`, `install-bud`, `uninstall-bud`, `INSTALL_FULL_LAYOUT`, and `uninstall`; update `ROADMAP.md` ("Decided") and `tests/test_bud_lifecycle.lua` for the multi-binary `install-bud` layout (Q1); forward `tam`'s matching subcommands to sibling `tam-grow`/`tam-wipe`.
- **Checks:** `tam-grow --help`, `tam-wipe --help`, `tam-wipe --list` (read-only), `test_wipe`, `test_look`, `test_upgrade`, `test-grow`, `test_bud_lifecycle.lua` (on temp roots only — never touch live `/var/lib/tamlinux` or any disk), `make check-repo`.
- **Done when:** `tam-grow` and `tam-wipe` build, install cleanly in temp roots, link no `libtam-render` or pager code, and all checks pass.

### NB37 — Launcher (`tam-go`)
- **Claim:** `src/go_main.c`, `src/run_cmd.c`, `src/doc_avail.c`, `src/start_cmd.c`, `src/start/*.c`, `src/upgrade.c`, `src/documentation.c`, `src/build_bud.lua`, `Makefile`, `tests/`, `VERSION`, `ROADMAP.md`, `work/`.
- **Version:** next `tam` command version (minor bump).
- **Work:** move `tam_cmd_run()` out of `src/upgrade.c` into `src/run_cmd.c`; extract lightweight `info`/`tldr` availability checks into `src/doc_avail.c` with no `render.h`/`tldr.h`/`archwiki.h` dependency; build `tam-go` linking `libtam` only; add `tam-go` to `src/build_bud.lua`, `install-bud`, `uninstall-bud`, `INSTALL_FULL_LAYOUT`, `uninstall`, and `tests/test_bud_lifecycle.lua` (completing Q1); forward `go`, `start`, and `run` from `tam` to sibling `tam-go`.
- **Checks:** `tam-go --help`, `tam-go --list`, `tam-go --check`, `tam-go run` (stub script), `test_start`, `test_bud_lifecycle.lua`, `make check-repo`.
- **Done when:** `tam-go` builds and installs cleanly without `libtam-render`, `wipe.c`, `install.c`, or `upgrade.c`, and all checks pass.

### NB38 — Help reader (`tam`)
- **Claim:** `src/tam.c`, `src/corpus.c`, `src/views.c`, `Makefile`, `tests/`, `VERSION`, `ROADMAP.md`, `work/`.
- **Version:** next `tam` command version (minor bump).
- **Work:** split `Makefile` `SRC` into `HELP_SRC`, `GO_SRC`, `GROW_SRC`, and `WIPE_SRC`; build `tam` from `HELP_SRC` only; remove unused `#include "upgrade.h"` and `#include "install.h"` from `src/corpus.c` and `src/views.c`; keep `tam_install_guard("tam")` active on read-only help commands (Q3), skipping it only when forwarding `grow`/`rollback` to `tam-grow`.
- **Checks:**
  - `HELP_SRC` contains none of `wipe.c`, `install.c`, `look_hw.c`, `upgrade.c`, `start_cmd.c`, `start/*.c`, `run_cmd.c`, or `where.c`.
  - `nm build/tam` contains zero `tam_cmd_wipe`, `wipe_*`, `tam_cmd_grow`, `tam_cmd_upgrade`, `tam_cmd_start`, `cmd_install`, `cmd_look`, or `cmd_where` symbols.
  - `make test`, `make sanitize`, and `make check-repo` pass.
- **Done when:** `tam` links no drive-erasing, install/upgrade, or launcher code and all checks pass.

### NB39 — Old commands still work (0.8.12 parity)
- **Claim:** `tests/`, plus minimal fixes in the owning split binary if any parity check fails.
- **Version:** patch bump only if code changes are needed.
- **Work:** run `lua5.5 tests/test_0_8_12_parity.lua build/tam` and `make check` against the split binaries (without modifying the live system). Confirm `bin/tam-man`, `bin/tam-info`, `bin/tam-tldr`, and `bin/tam-archwiki` continue to work through `tam`.
- **Checks:** `tests/test_0_8_12_parity.lua` passes 64/64 (or every intentional change since 0.8.12 is explicitly justified and updated with review) and `make check` passes.
- **Done when:** every 0.8.12 command passes through the split binaries with no regression.

## Verification of this design (NB34)

- Every `strcmp(arg, ...)` dispatch branch in `7e5f59c:src/tam.c` is present with an owner in the table above.
- `HELP_SRC` contains zero drive-erasing, install/upgrade, or launcher sources.
- `tests/test_0_8_12_parity.lua` passes 64/64 against both `7e5f59c` (`libtam 0.30.3`) and the split `build/tam` (`0.129.1`, NB39 / `W174`, with the three intentional post-0.8.12 help updates recorded in `tests/fixtures/0.8.12-commands/manifest.json`).
- `bin/tam-man`, `bin/tam-info`, `bin/tam-tldr`, and `bin/tam-archwiki` continue to delegate cleanly through `tam`.
- `make check` and `make check-repo` pass.
