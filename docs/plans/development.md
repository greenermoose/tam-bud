# tam development plan

**Plan status:** Active
**Reviewed:** 2026-12-16
**Scope:** Living integration contract for command 0.92.0 and corpus 0.166.4.
**Authority:** The developer's current decisions; [roadmap](../../ROADMAP.md),
[plan index](README), [corpus 0.31.0 work plan](knowledge-system-0.31.0.md),
the [upgrade/stage-switching plan](upgrade.md), [corpus build plan](corpus-build.md),
[developer loop plan](dev-loop.md), [pager quick keys plan](pager-quick-keys.md) and
[learning levels plan](learning-levels.md) and [external-links plan](external-links.md).
**Next action:** After the [container rehearsal](bear-swamp.md), follow [tam-zest slice 1](https://github.com/greenermoose/tam-zest/blob/dev/plans/P01-guest-image.md) for the desktop VM trial. Continue concept-first explanations and glossary expansion. Pilot and learner review remain unverified; record the remaining external-links acceptance details when available.
See the [learning levels plan](learning-levels.md). Package Test/Run/Release remain
developer-directed stages.
Disposable acceptance builds and live metadata checks have standing developer
authorization and need no per-run confirmation.

**Stage:** Develop. Milestones 1–16, the 0.30.0/0.31.0 knowledge overhaul and
the 0.31.0/0.32.0 upgrade workflow have landed in source. Package assembly and deployment remain separate,
developer-directed work. Maintain this living contract using the
[plan maintenance procedure](../plan-maintenance.md); closed plans are historical.

## Current organization contract

The approved [subject-library plan](subject-library.md) owns command 0.57.0 and
corpus 0.90.0. Eight subjects organize the canonical pages. Browse subjects,
Learn step by step, Search, and Sources provide the main entrances. Parent
metadata follows folder hubs; keyword metadata powers lookup; optional kinds
classify results. The old five-part layout is historical. Index formats stay
compatible; the current corpus makes a clean page-address break.

## Purpose and ownership

Give users one useful entry point for installing, learning, using, maintaining
and improving Tamlinux,
including offline and before the graphical desktop is running.

This repository owns the C command, bundled knowledge, tests and component
versioning. `libtam` owns the reusable C library. The `tamlinux` product owns
workstation assembly, installed cultivar metadata and the installation
framework. Existing component tools retain their owners; document or call them
through deliberate subcommand contracts rather than moving every `tam-*`
helper into this repository.

The delivered journey spine has five parts — **Installing, Learning, Using,
Maintaining, Improving**. Topic lookup/search and Guide/Man/Info reference access
are shared utilities; Beginner, Intermediate and Expert are independent reading
levels. Learning paths reuse pages across all parts. Every page has one
canonical logical home and may be linked contextually elsewhere. Corpus 0.31.0
declares five track values and explicit parent paths; older corpora may omit
parent metadata and retain directory-based hierarchy. Command 0.30.0 supplies
common Guide/Back/Help/Quit actions and in-reader Guide/Man discovery. The
[knowledge-system plan](knowledge-system-0.31.0.md) records the delivered
contracts and verification.

The 2026-10-12 requirements describe historical milestones 6–9; later decisions
below record their evolution. Rationale/depth commands, stateful learning and
installer execution remain deferred unless the developer assigns new work.

## Repository layout and workstream lanes

The repository has two independently developable workstreams:

- **Command (`src/`, `bin/`, `completions/`, `man/`)** — the C program that
  renders the corpus and links `libtam`, with its manual page.
- **Corpus (`knowledge/`, `tools/`, `tests/test_lint_corpus.py`)** — the authored
  semantic HTML, index generation and corpus checks. Corpus pages have no snapshots.

They are separate at the source and runtime levels: the binary loads its
corpus from `TAM_KNOWLEDGE_DIR` or the installed `DATADIR`, so a corpus edit
needs no recompile and a source edit needs no corpus change. Two agents may
edit the two lanes at once, each claiming only its lane's paths with
`tam-work` ([`AGENTS.md`](../../AGENTS.md)). Shared integration files (`Makefile`,
`tests/run.sh`, `tests/guide.sh`, `AI_PROVENANCE.md`, `README`,
`ROADMAP.md`, `docs/`) move by handoff, never concurrently. An agent working
on something that tightly couples the two — for example adding parser support
for a construct and then using it in the corpus — claims both lanes.

Corpus metadata builds require neither C compilation nor libtam. Lint rules
are derived from command sources without compiling them. Rendering checks use
an existing executable selected by `TAM_READER`, then `build/tam`, then `tam`
on PATH. Full integrated verification explicitly builds the command.

Build targets follow the lanes:

- `make` / `make all`: command and corpus.
- `make command`: only C compilation, with generated transitive header dependencies.
- `make corpus`: content-hashed incremental indexes/reports, preserving unchanged files.
- `make corpus-check`: incremental corpus validation and rendering, with no install/commit/push.
- `make preview PAGE=…`: incremental metadata build and source-page preview.
- `make test-command`: command checks, without corpus generation.
- `make corpus-and-test`: uncached corpus checks and tooling tests; no C compilation.
- `make test` / `make check`: full integrated verification, including uncached corpus checks.
- `make bench-corpus`: five-run workload medians/slowest times in disposable fixtures.

`CORPUS_CACHE=0` disables cached successes; deleting `build/corpus/` is safe.
The [incremental build plan](incremental-corpus-build.md) owns cache dependencies,
correctness/performance acceptance and the finishing-loop changes. Existing
standalone script entry points and generated corpus formats remain supported.
Corpus-only `make dev` uses fast checks and retains the optional tooling-test
and coverage prompts. It refreshes metadata after the page commit and updates
identity after the index commit, without repeating content validation.

## Command contract

| Invocation | Status | Behavior |
| --- | --- | --- |
| `tam` | Implemented | Concise introduction and starting points; reports command version and corpus version; exit 0 without launching a pager or writing state. |
| `tam --help` | Implemented | Concise usage and implemented commands; reports command version and corpus version; works without guide data or cultivar metadata. `tam help` is the same invocation. |
| `tam --version`, `tam -v`, `tam -V` | Implemented | Reports command version, bundled corpus version, libtam version, and installed Tamlinux cultivar version; report unavailable cultivar metadata explicitly. |
| `tam show [PAGE]` | Implemented | Open the local guide in the built-in pager when interactive (e.g. `tam show tam` opens `knowledge/tam.html`); readable text when piped or not a terminal. Explicit addresses and unique strongest exact names open a page. Tied exact names open a ranked topic guide. |
| `tam welcome` | Implemented | Explicit orientation; record welcome only after successful display. |
| `tam hello`, `tam hi` | Implemented | Friendly orientation shortcuts; exact aliases for `tam welcome`. |
| `tam go`, `tam start` | Implemented | Search and launch terminal activities. Opening the menu leaves graphics off. |
| `tam help TOPIC` | Implemented | Show command usage, open a Guide topic or search. |
| `tam explain` | Implemented | Open the search entrance, with secondary glossary and alphabetical page lookup (or clean text when piped). |
| `tam explain <topic>` | Implemented | Always display a dynamic topic guide for `<topic>` in the built-in pager (or clean text when piped), listing all matching pages with each page explained. Never takes you directly to a page. |
| `tam explain topics` | Implemented | Interactive hyperlinked topic browser in pager (or clean text when piped); supports `--level LEVEL`, `--terse` (slugs only for pipes/scripts), and `--verbose` (exhaustive keywords/summaries). |
| `tam inspect` | Implemented | Read-only host facts, capability detection, and system health findings (the old `tam install inspect` form is retired). Supports `--json`, `--check [ID]`. |
| `tam check [ID]` | Implemented | Structured offline Check Contract evaluation against system diagnostic probes (the old `tam install check` form is retired). Supports `--json`, `--terse`. |
| `tam man [SECTION] PAGE` | Implemented | Bare TTY use opens the manual discovery landing; named pages, sections, keyword lookup and section browsing route through the reader. Pipe mode prints landing guidance without prompting. |
| `tam info [MANUAL [NODE]]` | Implemented | System GNU Info manual, converted from Info format to semantic HTML with hyperlinked node hierarchy, menus, and cross-references; opens top-level dir or specific manual/node in pager. (Milestone 14, tam 0.22.0). |
| `tam install` `plan`/`apply`/`verify` | Not implemented | Unimplemented installer verbs report truthfully and exit non-zero; they follow the product installation framework. |
| `tam search [--json] TERM...` | Implemented | Returns a ranked list of corpus pages. Exact page names outrank shared keywords, and full term coverage outranks partial coverage. Use `--json` for scripting. |
| `tam ask <question>` | Implemented | Opt-in, grounded question answering over the corpus with mandatory citations; never starts a daemon. |
| `tam wipe [--list \| --review RUN_DIR]` | Source implemented; live image and hardware qualification pending | Inventory and offline firmware Purge from a Linux VT with reviewed media profiles and per-drive records. See the [wipe station guide](../wipe.md). |
| `tam upgrade` / `tam switch STAGE` | Implemented in source; real source-build acceptance pending | Discover Development/Test/Run/Release, compare independent versions, build selected source into isolated development-prefix generations, pin releases and recover. [TCK6–TCK8](upgrade.md) records implementation and remaining acceptance. |

`--pipe` explicitly requests text. `--terse` provides minimal machine tokens for piping situations; `--verbose` provides exhaustive details and diagnostics; default output adheres to the "Goldilocks" screen budget (≤24 lines). Redirected output contains no terminal
controls or browser prompts. Bare `tam`, `show`, `search`, help, version and
installation inspection never write welcome state. Successful explicit
`welcome` uses `$XDG_STATE_HOME/tamlinux/welcome_seen`, falling back to
`~/.local/state/tamlinux/welcome_seen`.

## Offline identity and the `ask` boundary

`tam` is offline by default: it parses and displays its bundled corpus with no
network access, no daemon and no mandatory external dependency, and it emits no
terminal controls when piped. External HTTP(S) links can be handed to the reader’s optional browser after a second activation; terminal OSC 8 controls can open them independently. The browser may access the network; the pager does not fetch pages. Milestone 9 adds a separate opt-in exception.
`tam ask` retrieves corpus context and cites it, and never starts, bundles or embeds a
daemon or model. The intended server is local, but the current client accepts
non-loopback `--server`/`TAM_ASK_SERVER` hosts and uses plain HTTP even for an
`https://` URL. Its help says local-only, so this is an unresolved implementation
and documentation discrepancy; do not send sensitive prompts to a remote
endpoint. Interactive model fetching asks for consent and shows a URL and
estimated size; the client does not display or verify an expected hash. Under
`--pipe` or any non-interactive invocation it errors instead of fetching. The core binary
stays offline and dependency-free; the optional model runtime remains external
and user-controlled. This boundary records the implemented offline default. Explicit upgrade
subcommands perform fixed-host GitHub metadata/source operations; browsing,
help and version commands remain offline.

## Implementation and packaging

Use C with `libtam`, following the selected Tamlinux language direction.
Keep the library separate; record its source revision and supported version
when introducing the dependency. Begin with a small Makefile and documented
development dependency paths. Builds must not modify a sibling library
checkout as a hidden side effect.

Ship semantic HTML with corpus-root-relative local links; readable text is
derived at runtime from the same source. Corpus pages have no golden snapshots.
Renderer fixtures do. Verify component behavior before documenting it.

Author topic metadata in the pages themselves and project it into a small
corpus index artifact at build time: each page declares a title, a one-line
summary and its keywords, plus level, track and prerequisites. These fields
also drive reader-visible filtering and navigation. Corpus 0.31.0 requires
explicit logical parents for authored pages, keeps the Guide root track empty,
and validates parent reachability, cycles, part-track ownership and breadcrumb
agreement. The sidecar hierarchy projection preserves the established TSV
columns and lets older command readers ignore the additive data. Three-track
corpora without parent metadata retain their prior directory fallback.
The index is the single lookup authority for `search` and `explain`; it replaces
the hand-written keyword table in `src/tam.c` and keeps the existing aliases and
the explain catalog as projections of that one source. The index must load once
and hold the existing startup budget.

Resolve knowledge and cultivar metadata through packaging configuration,
with documented development overrides. Do not assume one fixed `/usr/share`
path or a sibling source checkout at runtime. Support staged installation
with `PREFIX` and `DESTDIR`; workstation integration pins the command and
library separately. The package and XDG namespace stay `tamlinux` even
though the executable and source repository are named `tam`.

The guide is self-contained. Interactive browsing uses the built-in terminal
pager directly; `tam` parses and displays the bundled HTML natively without
requiring an external browser or pager. Local guides open without fetching
network content or requiring external tools.

Read-only self-inspection runs fixed external tools, never user commands, inside
a bounded envelope: `LC_ALL=C`, pager and colour neutralised, a short timeout,
captured standard streams and never an attached terminal; structured output is
preferred and parseable text is read under a stable contract. Findings carry a
severity, the evidence that produced them and a link into corpus help.
Privileged reads use `pkexec` only when it is present, with absolute paths, and
otherwise degrade to the non-privileged subset with a truthful warning; never an
interactive `sudo`. The opt-in `ask` surface talks to an already-running local
server and bundles no model or daemon.

## Versioning

The command version lives in `src/version.h` (`TAM_COMMAND_VERSION`) and is
reported by `--version`. Follow semantic versioning and **bump the version in
the same change that adds a feature**:

- **Minor** (`0.y.0` → `0.y+1.0`): any new feature or user-visible capability
  (a new subcommand or output mode). Corpus content versions independently.
  While the major is `0`, new features take the minor bump.
- **Patch** (`0.y.z` → `0.y.z+1`): backwards-compatible fixes and internal
  changes with no new capability.
- **Major**: reserved; not used before `1.0.0`.

The developer clarified on 2026-10-18: every newly prepared code build for him
must receive a version bump; changed code must not be delivered under a reused
version. Command and corpus version independently. Stage labels express
readiness rather than a numbering scheme. Compiling/installing an existing
numbered source commit preserves its versions, including when switching back
to a release. Full commits identify candidates independently of version text.
Release tags record both component versions (for example,
`tam-0.31.0-corpus-0.32.1`), so a corpus-only release has an exact identity.

Update the `--version` assertion in `tests/run.sh` to match, and note the
bump in the decision record below. Historical `work/history/` records keep the
version that shipped at the time; do not rewrite them.

The corpus version lives only in `knowledge/version` and follows the same
rules for corpus content: new pages or chapters take the minor bump,
corrections take the patch bump. A corpus-only release changes nothing in the
command lane: `tests/run.sh` reads the expected corpus version from
`knowledge/version`, `tests/guide.sh` discovers every page under
`knowledge/`, and `TAM_DEFAULT_CORPUS_VERSION` in `src/version.h` is only
the `unversioned` label shown for a corpus that has no version file.

## Historical delivered milestones

- **2026-10-19:** Command 0.31.2 and corpus 0.32.4. The renderer wraps the
  widest columns of a table that is wider than the terminal, never below a
  column's longest word or 12 cells, and stacks rows as `Header: value`
  records only when the narrowed columns still cannot fit. Topic lists are
  titled Topics A to Z and Keyword Index. The corpus drops topic keywords
  that misdirect to a page that does not cover them or mean nothing as a
  lookup. Corpus 0.32.3 (`b7a838f`) revised the welcome page.
- **2026-10-19:** Corpus 0.32.2, TCK9 (reliable corpus builds). `make corpus`
  always rechecks pages and Git metadata, preserving unchanged outputs.
  `make corpus-and-test` rebuilds before checks and replaces `test-corpus`.
  Focused, parallel and integrated verification passed; see the
  [corpus build plan](corpus-build.md). Command 0.31.1 is unchanged.

These entries record the behavior and vocabulary at delivery time. For current
commands use the contract above; for new work use the overhaul. Original plans
are retained with explicit dispositions in the plan index. Historical text
about snapshots, aliases or deployment is not a current operating procedure.

1. **Command foundation — done (2026-10-09).** Bare introduction, help,
   version and argument errors are implemented; the build links an installed
   `libtam`.
   `--version` reads the installed cultivar version from
   `$XDG_CONFIG_HOME/tamlinux/version` (falling back to
   `~/.config/tamlinux/version`), then `$TAMLINUX_VERSION`, and reports
   unavailable metadata explicitly. Deferred within this milestone: a
   `libtam.pc` pkg-config file and a versioned `libtam` SONAME.
2. **Offline guide — done (2026-10-09).** Corpus lookup, `browse`, `--pipe`,
   a native HTML-subset renderer (`src/render.c`) and an interactive pager
   (`src/pager.c`) are implemented; a relocated staged installation is
   verified. See the [offline-guide plan](offline-guide.md). The native
   renderer and pager handle display without requiring an external browser.
3. **Orientation and explanation — done (2026-10-09).** Added explicit
   `welcome` (`tam welcome`), successful-display state (`welcome_seen`), and
   curated `explain` topics (`tam explain <topic>`). See the
   [orientation and explanation plan](orientation-and-explanation.md).
4. **Installation inspection — done (2026-10-09).** Connected read-only
   `install inspect` to the product contract and implemented host facts,
   package tool detection, and recognized installation capabilities in C.
   See the [installation inspection plan](installation-inspection.md).
   Later installer plan/apply/verify operations remain deliberately unimplemented.
5. **Engine enhancements, table layout, and dynamic input — done (2026-10-09).**
   Standard input reading (`tam show -`, `tam explain -`), definition lists
   (`<dl>`, `<dt>`, `<dd>`) and space-padded table layout (`<table>`, `<tr>`,
   `<td>`, `<th>`) landed in `src/render.c`, together with the "Use"
   track pages (tam 0.8.0). A native manual-page subsystem (`src/man.c`) added
   `tam man` and hyperlinked cross-reference traversal (tam 0.9.0); 0.9.1 moved
   development installs under `~/.local/dev` and preferred the binary's own
   corpus.
6. **Corpus index and search — done (2026-10-13).** Replaced the hand-written
   keyword table (`src/tam.c`) with a corpus index generated from page metadata
   (`<meta name="keywords">`, `<meta name="summary">`, `<meta name="level">`,
   `<meta name="track">`, `<title>`, `<h1>`) projected into `knowledge/index.tsv`
   and `knowledge/index.json` via `tools/build-index.py`. Implemented `tam search
   [--json] TERM...` as the single search verb: retrieval is alias → field-weighted
   word score → substring/prefix, with a bounded, shown "did you mean" suggestion
   and a miss banner that lists top candidates with reopen commands and offers
   `tam man <query>` when appropriate. Fuzzy matches are suggestions, never an
   auto-redirect. `tam explain` keeps single-topic semantics and resolves
   multi-word queries through search. Bumper version to 0.10.0.
7. **Content-depth ladder and fading templates — done (2026-10-14).** Added
   Beginner (one worked, annotated example with expected output),
   Intermediate (example plus a completion task) and Expert (terse reference with
   links to `man`) fading template sections across core curated topics
   (`shell/jobs.html`, `shell/pipelines.html`, `filesystem/permissions.html`,
   `hardware/resources.html`). Implemented `src/depth.c` and `src/depth.h` for
   dynamic section extraction and in-page depth switching (`?level=NAME`);
   added `tam explain --level LEVEL <topic>` and catalog depth filtering;
   extended `tools/build-index.py` and `src/index.c` with level lists, track,
   and prerequisites; updated `tam search` and `--json` with depth indicators;
   added Bash completions for `--level`. Version bumped to 0.15.0.
8. **Read-only self-inspection findings and check contract — done (2026-10-14).** Grew
   `tam install inspect` into a read-only findings layer: structured finding
   model (`id`, `severity` in info/warn/error/critical, `evidence`, `help_link`,
   `summary`) and a versioned offline Check Contract
   (`{task_id, name, status, pass, fail, evidence, severity, help_ref, source, schema_version}`)
   that the deferred progression system can use as its assessment oracle. Implemented
   the Safe Execution Envelope (`LC_ALL=C`, bounded timeouts ≤500ms, captured
   standard streams, detached TTY, neutralized color) with a fixed whitelist of
   read-only system probes (`findmnt`, `systemctl`, `udevadm`, `pkexec`), and pure C
   POSIX primitives (`statvfs`, `uname`). Implemented `pkexec` detect-and-degrade
   rule (never assume privilege, never spawn interactive `sudo`, truthful warning finding
   when `pkexec` is absent). Added `tam install inspect --json`, `tam install inspect --check [ID]`,
   and `tam install check [ID]` (`--json` supported) subcommands. Findings deep-link
   into Maintain-track help (`maintain/rollback.html`, `maintain/recovery.html`,
   `maintain/logs.html`, `maintain/power.html`, `maintain/updates.html`). Updated
   Bash auto-completions and test suite. Version bumped to `0.16.0`.
9. **Opt-in grounded `ask` — done (2026-10-14).** Added `tam ask <question>`: retrieval
   over the corpus index with mandatory citations, fallback to `tam search` when no
   model is available, and the offline-by-default boundary described above. Bounded context
   (≤4 KB) with top-k retrieved corpus pages. Non-interactive invocations (`--pipe`,
   redirected stdout) missing server/model exit immediately with code 2 and exact refusal message;
   interactive invocations prompt with full disclosure before model fetch. Added `tam ask --json`
   emitting structured output. Added bash completions for `tam ask`. Version bumped to `0.17.0`.
10. **Navigation & Output Ergonomics (Quick Guide Index Return, Goldilocks Screen Budget, and Output Modifiers) — done (2026-10-14).**
    - **Quick Guide index navigation (`\``):** Bind backtick (`` ` ``) in the interactive pager (`src/pager.c`) to immediately return to the root Guide index (`index.html`) from any corpus page, subpage, or manual page, pushing the current exploration position to the history stack before jumping to allow easy return with `u`.
    - **Goldilocks Screen Budget & `tam explain topics`:** Enforce the rule that usage guides and command overviews must not spew so much detail that critical orientation scrolls off an 80×24 screen. Refactor bare `tam explain` to emit strictly the usage synopsis and navigation pointers (≤15 lines) with an explicit notice that a special hyperlinked `tam explain topics` page is available, avoiding the 29-topic catalog dump.
    - **Interactive Hyperlinked Topics Pager:** In a terminal, `tam explain topics` launches inside `tam`'s built-in interactive pager, displaying available topics as live hyperlinks so users can easily select and navigate directly to any explanation. Under `--pipe` or non-TTY, it outputs clean formatted text.
    - **Piping Modifiers (`--terse` and `--verbose`):** Offer `--terse` for minimal machine-friendly tokens suited for shell pipelines and scripts (`tam explain topics --terse` emits one topic slug per line, ideal for `fzf`, `grep`, and `while read`; compact check statuses) and `--verbose` for exhaustive diagnostics and keyword arrays. Condense `tam --help` to ≤20 lines by consolidating redundant per-subcommand flag variants. Default outputs remain "Goldilocks" (human-friendly and bounded).
11. **Maintain track knowledge corpus expansion — done (2026-10-14).** Authored comprehensive "Maintain" track knowledge pages providing foundational system health and reliability documentation: `maintain/index.html` (hub page), `maintain/updates.html` (non-disruptive updates, inode unlinking, 3-tier package architecture: OS base vs Tamlinux packages vs Mise user tools), `maintain/rollback.html` (Btrfs Copy-on-Write snapshots, Home Manager generation rollbacks), `maintain/logs.html` (truthful system diagnostics, filtering `journalctl` by boot, unit, and priority, kernel ring buffer `dmesg -T`), `maintain/power.html` (3-stage power progression: DPMS monitor blanking, RAM suspend, zero-watt S4 disk hibernation, and safe display wake via `Shift` key), and `maintain/recovery.html` (emergency disaster recovery: virtual consoles `Ctrl+Alt+F2`–`F6`, Magic SysRq `REISUB` sequence, live USB chroot repair). Applied Beginner/Intermediate/Expert fading templates across core topics; integrated into depth ladder and `tam explain topics`; updated `tam_index_lookup_alias` in `src/index.c` with two-pass resolution (exact topic match taking precedence over keyword aliases); refreshed test suite and golden text snapshots. Version bumped to `0.19.0`.
12. **User Guide Table of Contents, Botanical Analogy, and tam(1) Manual Page — done (2026-10-14).** Re-architected the root offline User Guide (`knowledge/index.html`) into a comprehensive 7-part Overarching Table of Contents retitled to "The Tamlinux User Guide" and organized around Fred's core architectural triad: Using, Maintaining, and Improving your workstation (incorporating the full scope of planned user-facing chapters from Plan 26 and Omarchy manual). Authored `knowledge/ecosystem/terminology.html` introducing Tamlinux's core conceptual framework analogy (Greenhouse = hardware resources, Pot = boot loader or VM, Nut = minimal bootable system image / UKI, Root-stock = base Linux distro, Cultivar = Tamlinux desktop shell and application suite) with full Beginner/Intermediate/Expert fading templates. Authored the standard Section 1 manual page `man/tam.1` covering all subcommands, pager keyboard controls, output modifiers, environment variables, files, and cross-references. Updated `Makefile` to install `man/tam.1` into `$(MANDIR)/man1/tam.1`. Enhanced `src/man.c` to locate in-tree and installed development manual pages. Extended `cmd_show()` in `src/tam.c` to route `topics`, `tam:topics`, and `man:*` directly through the document loaders for seamless interactive and `--pipe` navigation. Bumped version to `0.20.0`.
13. **"Improve" Track Knowledge Corpus Expansion — done (2026-10-14).** Authored comprehensive "Improve" track knowledge pages empowering users and autonomous AI agents to optimize, script, and hack their Tamlinux workstations: `knowledge/improve/index.html` (hub page), `knowledge/improve/efficiency.html` (zero-polling architecture, inotify, epoll multiplexing, Wayland compositor event sockets), `knowledge/improve/zram.html` (memory compression with ZRAM, zsmalloc, LZ4 vs zstd tradeoffs), `knowledge/improve/terminal.html` (sub-10ms shell startup latency, Micro editor live disk reload Virtue V11, foot Wayland terminal architecture), `knowledge/improve/scripting.html` (defensive Bash headers `set -euo pipefail`, safe argument `"$@"` forwarding, `tam-*` vs `fred-*` namespace separation Decision D131), `knowledge/improve/toolchains.html` (native C compilation with GCC/Clang and libtam, `-O2` and `-march=native` optimization flags, isolated Git worktrees, `tam-work` scope reservations), and `knowledge/improve/ai-performance.html` (physics of local autoregressive token generation, memory bandwidth bounds, quantization formats Q4_K_M vs FP16, KV cache memory scaling). Applied Beginner/Intermediate/Expert fading templates across core subtopics; updated User Guide Part V links; updated `tests/guide.sh` and `tests/run.sh`; regenerated corpus index (43 entries) and golden snapshots; installed development build under `~/.local/dev`. Bumped version to `0.21.0`.
14. **Native GNU Info Subsystem (`tam info`) — done (2026-10-15).** Added GNU Info documentation as an authoritative, first-class documentation layer alongside system manual pages (`tam man`) and the curated guide (`tam show`). Implemented `tam info` to browse the system Info directory (`/usr/share/info/dir`) and `tam info [MANUAL [NODE]]` to navigate specific GNU manuals (Bash language specification, Coreutils, GCC, Make, GDB, GNU C Library 20-volume guide). Implemented `src/info.c` and `src/info.h` to locate `.info` and `.info.gz` files along `INFOPATH`, parse node headers (`\x1F`, `Node`, `Next`, `Prev`, `Up`), read tag tables for $O(1)$ random-access seeking, convert menus into hyperlinked lists, and rewrite cross-references (`*Note ...`) and manual links (`man:`) into live hyperlinks. Added virtual URI routing `info:MANUAL[/NODE]` in `corpus_load` for seamless cross-system navigation. Added dedicated node navigation keys in `src/pager.c` (`n` next, `p` prev, `u` up, `t` top, `i` info dir). Provided lightweight `bin/tam-info` wrapper script and Bash shell completions. Version bumped to `0.22.0`.
15. **Topic Guides, Dynamic Keywords, & tam Architecture — done (2026-10-15).** Redesigned `tam explain` to display dynamic topic guides rather than navigating directly to documentation pages (`tam show` remains the direct page navigation tool; `tam 0.23.0`). Invariant: `tam explain` always displays a topic guide in the built-in pager (or clean formatted plain text with link references under `--pipe`/non-TTY); it never opens a page directly. Topic guides are formatted lists of pages matching a topic or keyword, with each page explained via its metadata summary. Dynamically generated the list of topic keywords from `<meta name="keywords">` and `<meta name="topic">` tags across the corpus; typing bare `tam explain` launches the built-in pager with the full list of topic keywords to page through. Authored dedicated `knowledge/tam.html` page (`tam show tam`) detailing the C implementation, all Makefile targets (`all`, `command`, `corpus`, `test`, `test-command`, `test-corpus`, `check`, `install`, `uninstall`, `clean`, `FORCE`), libraries and compiler chain (`libtam`, `zlib`, `CC`, `CFLAGS`, `CPPFLAGS`, `LDFLAGS`, `RPATH`), and the complete Develop -> Test -> Run -> Release lifecycle via `tamlinux-packages` and Nix/Home Manager. Bumped version to `0.23.0`.
16. **Decoupled Versioning & Knowledge Corpus Alignment — done (2026-10-15).** Decoupled the version numbers of the `tam` command binary (`src/version.h`, `TAM_COMMAND_VERSION` = 0.24.0) and the offline knowledge corpus (`knowledge/version` = 0.24.0). Implemented dynamic discovery in `src/tam.c` (`tam_corpus_version`, `tam_corpus_build_id`) loading version and build metadata from the knowledge root. Bare `tam` and `tam --help` report command version alongside corpus version; `tam --version` reports command, corpus, libtam, and cultivar metadata. Added `tam hello` and `tam hi` as top-level orientation aliases. Reviewed and aligned all corpus pages with top-level `tam inspect` and `tam check` (updating `maintain/index.html`, `maintain/updates.html`, `maintain/rollback.html`, `maintain/power.html`, `maintain/recovery.html`, `install/index.html`, `hardware/resources.html`, `welcome.html`, `index.html`, `tam.html`). Enriched ecosystem documentation with the botanical Fruit application layer (`knowledge/ecosystem/terminology.html`) and command varieties (`*-nut`, `*-root`, `*`), Fred's 6 Guiding Principles (`knowledge/ecosystem/philosophy.html`), and user alias guidelines (`knowledge/shell/index.html`). Version bumped to `0.24.0`.

Milestones 6–16 derive from the 2026-10-12 `tam` help and self-inspection
requirements and Fred's 2026-10-15 topic guides, command architecture, and decoupled versioning guidance.
The reasoning still belongs in the private decision ledger; this
plan is the public projection and is revised when those decisions are recorded.

The first slice developed independently of desktop migration. Later installer
plan/apply/verify work follows the product framework.

## Current implementation and deferred work

The five-slice [knowledge-system overhaul](knowledge-system-0.31.0.md) delivered
command 0.30.0 and corpus 0.31.0. The [pager quick keys plan](pager-quick-keys.md)
delivered command 0.34.0 and corpus 0.35.1 (TCK15–TCK19): pager link keys `]`
and `[`, search-only `N`, status row `L<cursor> <first>-<last>/<total>`, `=`
address display (`Path = <address>`), `page:` addresses in `tam show`, `\` guide
search, labelled search prompts, `tam:help` and prompt action links, and the
Guide index Quick keys table. Full test evidence and remaining package review
limits are recorded in those plans.

The [learning levels plan](learning-levels.md) is in progress. TCK20 delivered
the teaching contract, [`docs/corpus-pedagogy.md`](https://github.com/greenermoose/tam-alot/blob/dev/docs/corpus-pedagogy.md), with
page templates in `docs/templates/`. TCK21 delivered the sticky level lens,
status row and level bar (command 0.37.0; banner ranking corrected in 0.37.1).
TCK22 delivers pager folds and self-quiz keys (Enter, `r`, `*`), section-end
pipe answers, block-level filtering, generated section labels, asides and
risk labels (command 0.38.0 / corpus 0.37.1). Fold state stays on the current
page, persists through lens changes and resets on page navigation. Section
labels alone identify levels in All; there is no extra gutter. Lint checks
reject manual level prefixes, incomplete quizzes and unlabeled privileged
examples. TCK23 source delivers the three pilot pages, goal-path hub, First
steps and Keep it healthy, with captured examples, folded quizzes and a
read-only maintenance capstone (corpus 0.38.0). After the review gate was
reported, the developer directed "Continue". TCK24 adds 36 can-do skill cells,
self-placement, 12 laddered glossary terms, an annotated bibliography,
validated kind/skills and teaching references, additive sidecars and a
coverage/gap report (corpus 0.39.0). Legacy pages remain valid; anatomy and
quiz gaps warn during migration. Pilot/learner review remains unverified.

TCK25's Using part is implemented as corpus 0.40.0. All six logical pages
declare their job, instructional pages map skill cells, and anatomy checks
are fatal for completed Using while other parts still warn. Jobs examples
target only owned disposable children; desktop tasks describe sourced defaults
and explicit undo without claiming GUI acceptance. The three level paths now
use stages, checkpoints and capstones; Command-line fluency is a new goal path.
Goal-path skills can span visited levels while page skills remain constrained
to declared levels. Pilot/learner and packaged acceptance remain unverified.

Corpus 0.41.0 migrates rollback and emergency recovery to the teaching
contract: captured scratch/read-only examples, folded quizzes and mapped
skills, plus Snapshot, Generation and Virtual console glossary pages.
Keep it healthy uses the Intermediate recovery-planning lesson. The lessons
separate product return, mutable data and native boot state, and teach SysRq
limits without invoking it. Maintaining remains partially migrated;
part-wide enforcement stays off. See the [verification record](../../work/history/2026-10-21-tam-recovery-learning.md).

Corpus 0.42.0 migrates boot, boot-fallback (`maintain/boot-recovery.html`)
and Snapper, with captured read-only/scratch exercises and folded quizzes.
It corrects Snapper types, comparison endpoints and option semantics and
separates checkpoint creation, menu generation, boot and restoration. Rescue
is a four-stage Intermediate-to-Expert goal path with a scratch decision
capstone. Logs, power, resources, packaging and hub migration remain before
Maintaining enforcement. See the [verification record](../../work/history/2026-10-21-tam-boot-rescue-learning.md).

Corpus 0.42.3 migrates logs and power: captured read-only examples, full
Beginner/Intermediate anatomy, skill mappings and folded questions at all levels.
Logs distinguish empty selection, structural integrity and causal evidence;
power separates capabilities, selection, actual transitions and energy claims.
Resources, packaging and the hub remain before Maintaining enforcement.
See the [verification record](../../work/history/2026-10-22-tam-logs-power-learning.md).

Corpus 0.43.2 completed Maintaining and 0.43.8 completed Improving, with
track enforcement. Corpus 0.44.0 adds twelve foundational glossary entries,
a Guide index link and first-use explanations ([record](../../work/history/2026-10-27-tam-foundation-glossary.md)).
Corpus 0.45.0 revises Learning and Installing lessons, enables tagged-section
enforcement in every part and adds six goal paths. TCK25 source implementation is complete; wider concept explanations and
glossary coverage remain. Pilot, learner and packaged acceptance are pending. The [external-links plan](external-links.md) tracks command 0.44.0’s integrated browser handoff; Fred reports it works, while the candidate, environments and full acceptance matrix remain unrecorded.

Deferred work has no reserved command version: installer plan/apply/verify,
stateful `tam learn`, compound shell parsing, new `why`/depth/trace commands,
expanded CS content, AI hardware estimates, writable settings, localisation and
wider distribution profiles. See the roadmap for dependencies. Fuzzy
matches remain suggestions; external viewers remain unnecessary. TTY/VT,
boot-rescue and Snapper pages have already landed (corpus 0.27.0, 0.29.0 and
0.30.0 respectively); they are not future page requests.

Package delivery and Test/Run/Release follow developer-controlled stages.
Physical Linux-console/Foot acceptance left open by the pager portability
record remains explicit in that plan and the index; it is not silently closed.

## Acceptance evidence

- Bare invocation exits 0, prints useful starting points and never launches
  the pager or creates state, including with terminal input/output.
- Piped output and `--pipe` are readable and contain no control sequences.
- The built-in renderer needs no external viewer; a missing corpus or cultivar
  metadata produces useful, truthful diagnostics and help remains usable.
- Curated explanation handles misses and shell-looking strings as data.
- A staged package runs away from the source tree; relative guide links work
  offline. Inspect changes no configuration or installation state.
- Compile with warnings enabled and run focused command/integration tests
  and sanitizer checks. Measure startup, binary size and memory before
  describing performance targets as achieved.
- `tam search "change file owner"` reaches the permissions page from a
  canonical query set; a miss prints the bounded candidate banner and exits 1;
  a fuzzy match is shown, never auto-opened. The corpus index and the explain
  catalog derive from one source and stay consistent, and the existing aliases
  remain covered.
- `tam explain` resolves a curated topic and treats shell-looking input as data;
  multi-word queries resolve through search.
- Self-inspection emits machine-readable findings, never executes user
  commands, and degrades truthfully with a warning when `pkexec` is absent.
- `tam ask` cites corpus pages when a local model answers, refuses with the
  documented message under `--pipe`, and never fetches or starts a server
  without interactive consent.

## Decision record

- **2026-12-20** — Command 0.93.0 (minor): target XBPS preflight and ownership checks for Void (`void-runit`). Parses `<root>/var/db/xbps/pkgdb-0.38.plist` and `.<pkg>-files.plist` strictly in Lua (covering `files`, `conf_files`, `links`, active `alternatives`, and metapackages without file lists, while skipping `dirs` and failing closed on malformed metadata), checks Void build tools (`lua5.5`, `diffutils` `cmp`, `libsystemd` link probe) and runtime prerequisites (runit tools/services, `/usr/libexec/xdg-desktop-portal*`, DejaVu/Noto/Void symbols fonts), and keeps unsupported Grow actions blocked on `void-runit`.
- **2026-12-20** — Command 0.93.1 (patch): harden Void XBPS preflight and ownership checks. Rejects duplicate `<dict>` keys in plist parsing, confines XBPS directory (`var/db/xbps`), `pkgdb-0.38.plist`, and `.<pkg>-files.plist` reads strictly inside the canonical target root with `O_NOFOLLOW`, distinguishes legitimate fileless metapackages (`installed_size == 0`, no `metafile-sha256`, no `conf_files`) from missing required file lists or uncertain ownership, and enforces the `void-runit` refusal guard in `transaction.install_plan()` and `transaction.run()` after resolving the target root.
- **2026-12-20** — Command 0.94.0 (minor): enable guided Grow installation, update, recovery, rollback, verification, and removal on Void (`void-runit`) with XBPS and runit. Reuses versioned `/usr/bin/lua5.5` and skips `systemctl --user daemon-reload` in `session.lua` for runit and OpenRC, manages stock Void `/etc/issue` (leaving `/etc/motd` and `/var/service` untouched), prints runit desktop service and NetworkManager handover/revert steps, enforces Internet-only sources in `guide.lua` and `sources.lua`, keeps `chop`, `pack-media`, and `serve` blocked (`void_pending`), and preserves all XBPS ownership and target-containment checks across `--plan` and `--root` transaction boundaries.
- **2026-12-20** — Command 0.94.1 (patch): the Void NetworkManager handover prints D-Bus setup only with the desktop services, and its undo recreates the exact `dhcpcd` and `wpa_supplicant` links found (including custom targets) instead of always relinking `dhcpcd`. Entries that are not plain links stop the handover and point to `tam grow help void`.
- **2026-12-20** — Command 0.94.2 (patch): guided Grow selects available DMI strings and uses the system vendor and sysfs fallbacks when hardware metadata is null.
- **2026-12-20** — Command 0.94.3 (patch): on Void, Grow drops each `/etc/issue` welcome line whose `\S{...}` field is missing or empty in the target os-release (`/etc/os-release`, then `/usr/lib/os-release`, as agetty reads them), so the Build line is omitted when Void has no `BUILD_ID`. Alpine already drops such lines; Arch fills Build from `BUILD_ID=rolling`.
- **2026-12-21** — Command 0.94.4 (patch): on Void, the guide's next steps say to restart the computer after enabling the desktop services and any NetworkManager handover, before running `tam-desktop`. udevd runs from boot, so elogind's seat rules, installed by Grow, are not applied to `/dev/dri/card0` until the next start; without the restart `tam-desktop` stops with `cannot take GPU` (slowhp, Plan 79 Slice 14). Corpus 0.166.8 (patch) says the same in install-help topic 7 with the symptom text. Alpine is unchanged pending evidence: its printed `setup-devd udev` turns udev on only after Grow has installed the rules (not checked on hardware), and whether a restart is needed when udev was already on is unconfirmed.
- **2026-12-20** — Corpus 0.166.5 (patch): Volume 0 `install.html` replaces the retired Void readiness stop with a pointer to `tam grow help void`. `docs/install-help.txt` gains topic 7, VOID LINUX WITH RUNIT: glibc or musl, unsupported routes, XBPS bootstrap, guided install, runit desktop services, NetworkManager handover and its undo, lid, rollback and removal.
n- **2026-12-19** — Command 0.92.0 (minor). Grow checks the local Chromium package, native portal and input method for the clean Arch profile. Existing installations keep their current checks.

- **2026-12-14** — Command 0.84.12 (patch). P35 review fixes.
  `source_snapshot.lua` runs its `git checkout` with a private
  `GIT_INDEX_FILE`; the 0.84.6 version rewrote the index of every source
  clone it built from, leaving staged reversions in the shared checkouts.
  `look_hw.c` CPUID feature tables now match the bit positions and names
  in Linux `cpufeatures.h` (0.84.10 dropped `lm`, `rdtscp` and `pdpe1gb`
  and reported `tbm` for `perfctr_core`). Version note: feature names now
  follow `/proc/cpuinfo` (`pni`, `fma`, `sha_ni`, `lahf_lm`, `abm`). Hosts
  without CPUID still report cores and caches. `source-build.json` no
  longer lists `libcpuid`.
- **2026-12-17** — Command 0.90.0 (minor): wire `tam-moon` and its Lua 5.5 C modules (`usr/lib/lua/5.5/ffi.so` and `usr/lib/lua/5.5/bit.so`) into Grow (`manifest.lua` exact standalone allowlist, `build.lua` component build/cache schema `v5` with bootstrap `LUA_CPATH_5_5` and `PATH` for downstream builds, `sources.lua` optional-component handling for older `0.7.27`–`0.8.5` cultivars, and `chop.lua`/`grow/main.lua` stump-cut preservation into `/usr/lib/tamlinux/grow/lua/`). Corpus version unchanged.
- **2026-12-18** — Command 0.90.1 (patch): pin the Lua 5.5 ports of `libtam` 0.30.3 and `tam-alot` 0.166.4 in `source-build.json`, so Grow builds Tamlinux 0.8.6 with every component at its dev head. Corpus version unchanged.
- **2026-12-18** — Command 0.90.2 (patch): Grow builds `libtam` and `tam-moon` (and every component of a cultivar without `tam-moon`) with `MAKE_TIMER=`, because the tam-idol 1.8.1 Make timer needs `ffi` and `bit`, which exist only once `tam-moon` is staged. Corpus version unchanged.
- **2026-12-19** — Command 0.91.10 (patch): `tam grow help [TOPIC]` reads the installation help, which is now installed with Grow. The Alpine topic covers disk encryption, swap, USB ports, 2.4 GHz cards and the lid.
- **2026-12-19** — Command 0.91.9 (patch): the guided Alpine installation ends with the commands that turn on NetworkManager for wired and Wi-Fi connections. It leaves an `/etc/network/interfaces` with more than plain DHCP to the person installing.
- **2026-12-19** — Command 0.91.8 (patch): the login profile greets people after a console or SSH login and keeps the time in `$XDG_STATE_HOME/tamlinux/last_login`; `~/.hushlogin` turns it off. On Alpine, Grow empties an unedited `/etc/motd` and restores it on uninstall.
- **2026-12-19** — Command 0.91.7 (patch): the installed login profile sets `hi`, `hello` and `start` at an interactive prompt when the names are free, so they work in Alpine's `ash`.
- **2026-12-19** — Command 0.91.6 (patch): `tam grow fetch` refreshes an existing `tamlinux` clone when it lacks the requested cultivar. Without `CULTIVAR=`, the clone's own HEAD still decides.
- **2026-12-19** — Command 0.91.5 (patch): on Alpine, write the Tamlinux welcome to `/etc/issue`, the only file BusyBox `getty` reads. An edited file is left alone, and uninstall restores Alpine's text.
- **2026-12-19** — Command 0.91.4 (patch): run the guided installation on Alpine as root with a build user, add `tam grow resume`, remove private copies left by killed installations, and record the real rootstock in a delivery.
- **2026-12-19** — Command 0.91.3 (patch): install, verify, roll back and uninstall an Alpine cultivar, refuse a cultivar built for another rootstock, leave systemd-only files out of Alpine stages, and make `rollback` undo an interrupted installation.
- **2026-12-19** — Command 0.91.2 (patch): rewrite shell commands that start Lua by its bare name when staging for Alpine, which ships only `lua5.5`.
- **2026-12-19** — Command 0.91.1 (patch): call `cp` and `uname` in `/bin` and Lua as `lua5.5`, paths that exist on both Arch and Alpine, and rewrite Lua interpreters across the whole staged Alpine cultivar.
- **2026-12-19** — Command 0.91.0 selects Alpine apk dependencies, checks OpenRC and links the seat APIs before a build. Guided delivery remains pending.
- **2026-12-18** — Command 0.90.4 / Corpus 0.166.4 (patch): walk and fix the source-path installation instructions across `README`, `docs/install-help.txt`, `knowledge/tamlinux/install.html`, `knowledge/tamlinux/no-network.html`, and `grow/lua/tam_grow/sources.lua` (`README-OFFLINE.txt` template): document the bare-Arch `tam-moon` (`~/.local`) and sibling `libtam` bootstrap steps, fix offline media repository paths (`repos/*.bundle` instead of `repos/*.git`), add required `--media` / `--repos` flags, update `README` for guided `make` / `make install`, and drop stale `libcpuid`.
- **2026-12-18** — Command 0.90.3 (patch): fix B9 so `tam look` (`src/look_hw.c`, `src/install.c`) and `tam grow preflight` (`grow/lua/tam_grow/preflight.lua`) still warn about `nouveau` atomic modesetting when `/sys/module/nouveau/parameters/atomic` is unreadable without root (mode `0400`), falling back to `/proc/cmdline` and `/etc/modprobe.d` + `/usr/lib/modprobe.d` with wording that distinguishes requested settings (including the initramfs caveat for `modprobe.d`) from the live driver parameter. Corpus version unchanged.
- **2026-12-16** — Command 0.89.2 (patch): port `tam-bud` (`Makefile`, `source-build.json`, `src/upgrade.c`, `bin/tam-upgrade`, `src/build_bud.lua`, `grow/`, `tools/`, `tests/`, `.githooks/pre-push`, and active install docs) from LuaJIT to Lua 5.5 so every script runs unchanged under stock `lua` 5.5.1 (with `ffi.so`/`bit.so`) and `tam-moon`. `Makefile` defaults to `LUA ?= lua` and uses `CORPUS_LUA` (`tam-moon` when available, falling back to `$(LUA)`) for `assemble-corpus.lua`, `build-index.lua`, and `lint-corpus.lua`. Grow prerequisites add `lua` while keeping `luajit` transitionally until remaining consumers migrate. Corpus version unchanged.
- **2026-12-16** — Command 0.89.1 (patch) resolves the cultivar's packages as the build user when guided Grow runs as root, through `tam grow deps --json`. Git refuses to let root read another user's clone, and the error was swallowed, so the bud's built-in package list was used instead. Root does not mark the clones as `safe.directory`, because their Git configuration could then run commands as root. A failure or an invalid package name now stops step 2.
- **2026-12-16** — Command 0.89.0 (minor) adds `--build-user NAME` to `tam grow guide` and `BUILD_USER=` to `make install` so root runs fetch, build, and verify as an ordinary user via `/usr/bin/runuser` (with `HOME` set) while keeping the `pkexec` route for non-root hosts, and detects containers (`/run/.containerenv`, `/.dockerenv`, `$container`) in `tam look` and Grow guide to treat `operstate=unknown` as undecided, suggest container removal instead of Snapper, and mark host hardware, `pkexec`, Btrfs, `systemd`, and DRM checks as not applicable in a container.
- **2026-12-16** — Command 0.88.2 (patch) skips Grow's desktop-session check only when `/run/systemd/system` is absent and `/run/systemd/sessions` holds no sessions, as in a plain container. The second path covers elogind on Void. Otherwise a failing `loginctl` still stops Grow.
- **2026-12-16** — Command 0.88.1 detects Void before the Arch package workflow. Corpus 0.165.1 and the plain-text help document the verified Void glibc bud build for K87.
- **2026-12-16** — Command 0.88.0 (minor) adds verbosity levels `0..3` (`-q`/`--quiet`, default `1`, `-v`/`--verbose`, `-vv`, `--verbosity 0..3`) to `tam grow apply` (`grow/lua/tam_grow/main.lua`, `transaction.lua`), with immediate stdout flushing, phase milestones, periodic copy/verify progress counts, phase timings, integration file diffs, and per-file tracing.
- **2026-12-15** — Command 0.87.0 (minor) and corpus 0.165.0 (minor) complete Bear Swamp 0.8.5 (K80 / TCK39.3) hardware diagnostics (`tam look` and `tam grow preflight`/`guide` probes for storage, network, low RAM, Apple SMC/`mbpfan`, `hid_apple`, Broadcom Wi-Fi, `forcedeth`, dual-GPU, `nouveau.atomic`, and GeForce 9400M) and synchronized Volume 0 / `docs/install-help.txt` entries for all 11 observed blockers.
- **2026-12-15** — Command 0.86.0 adds Go and topic help. Corpus 0.164.0 adds the quick tour. See [terminal interactions](../../arch/terminal-ux.md).
- **2026-12-14** — Command 0.85.0 (minor). Add `{{#each}}` list loops to the
  Guide template engine (`src/template.c/.h`): recursive range renderer,
  scope-stack lookup, `@index/@count/@first/@last`, no expressions or
  filters; `tam_template_render` remains as a wrapper. Rewrite `tam:paths`
  (`templates/paths.html`, `src/views.c`) as a compact category-first
  index with structured `categories[]`/`paths[]` data; the pre-rendered
  blob variables stay bound (deprecated) and the no-template fallback
  uses the same layout. Levels now ride on index path links and the
  `anchor` field fixes the raw-vs-encoded id mismatch. See
  `tam-paths-template-loops.md` (TCK40) and W55.
- **2026-12-14** — Command 0.84.13 (patch). Restore preserved `tam.*` LuaJIT
  modules into `usr/lib/tamlinux/grow/lua` in `chop.lua` (`preserve_bud`) so
  `tam grow` works after `tam chop` without leaving unmanaged files under
  `/usr/share/tamlinux/lua` that block a subsequent re-grow.
- **2026-12-14** — Command 0.84.11 (patch). Harden `tam chop` (`grow/lua/tam_grow/chop.lua`,
  `grow/arch-rootstock`) for Mac connectivity and hardware preservation (`b43-firmware`,
  `broadcom-wl`, `broadcom-wl-dkms`, `dkms`, `linux-headers`, `linux-lts-headers`,
  `mbpfan`, `mbpfan-git`, `zram-generator`), protect installed Broadcom Wi-Fi packages in
  the safety floor, preserve `luajit` and `usr/share/tamlinux/lua` when keeping
  `/usr/bin/tam` (removing them on `--self`), and add `brightnessctl`, `pipewire-pulse`,
  and `pipewire-alsa` to `grow/arch-packages` (K78 / Bear Swamp 0.8.3).
- **2026-12-14** — Command 0.84.10 (patch). P35 step 6: rewrite `look_hw.c`
  CPU probing with GCC `<cpuid.h>` (vendor, brand, family, model, stepping,
  flags), sysfs `/sys/devices/system/cpu/cpu0/cache/index*/size` and core
  counts from `/proc/cpuinfo`; drop `libcpuid`. Version note: the codename
  field now carries the brand string, so `tam look` output changes there.
- **2026-12-14** — Command 0.84.9 (patch). P35 step 5: remove `libxkbcommon`
  from Grow preflight and `arch-packages`.
- **2026-12-14** — Command 0.84.8 (patch). P35 step 4: remove
  `wayland-protocols` from Grow preflight and `arch-packages`.
- **2026-12-14** — Command 0.84.7 (patch). P35 step 3: remove `libdrm` from
  Grow preflight and `arch-packages` (headers now come from linux-api-headers).
- **2026-12-14** — Command 0.84.6 (patch). P35 step 2: `source_snapshot.lua`
  extracts the pinned tree with `git --work-tree=<root> checkout -f <rev> -- .`
  instead of `git archive` plus bsdtar, and keeps `check_links`; drop
  `libarchive` from Grow preflight and `arch-packages`.
- **2026-12-14** — Command 0.84.5 (patch). P35 step 1: remove `json-c` from
  Grow preflight (`grow/lua/tam_grow/preflight.lua`) and `grow/arch-packages`;
  no Tamlinux code uses it.
- **2026-12-14** — Command 0.84.4 (patch). Add `usr/share/tamlinux/lua` to
  `grow/lua/tam_grow/manifest.lua` allowed placements and add cultivar-relative
  `share/tamlinux/lua/?.lua` to `grow/main.lua`.
- **2026-12-14** — Command 0.84.3 (patch). Stage `libtam` `share/tamlinux/lua/`
  into `/usr/share/tamlinux/lua` and the cultivar tree in `grow/lua/tam_grow/build.lua`
  so installed `tam grow` and cultivar LuaJIT tools resolve `tam.*` modules on
  bare rootstocks without pre-installed `libtam`.
- **2026-12-14** — Command 0.84.2 (patch). Include `repos/libtam/lua/?.lua` in
  `build.lua` `LUA_PATH` alongside the staged `libtam` prefix so `luajit` build
  tools (such as `tools/assemble-corpus.lua`) resolve `tam.*` modules on bare
  rootstocks without pre-installed `libtam`.
- **2026-12-14** — Command 0.84.1 (patch). Export `LUA_PATH` from the staged
  `libtam` cache in `grow/lua/tam_grow/build.lua` so bare-rootstock Grow builds
  resolve `tam.*` LuaJIT modules without pre-installed `libtam`; parse
  `look.hardware.cpu.brand` and avoid duplicate recovery error printing in
  `guide.lua`.
- **2026-12-14** — Command 0.84.0 (minor) and corpus 0.163.1 (patch). Add
  guided installation (`tam grow guide` via `grow/lua/tam_grow/guide.lua`),
  bare-rootstock static `make` fallback with staged `libtam` LuaJIT modules,
  plain `make install` routing to guided install while keeping explicit
  `PREFIX`/`DESTDIR` noninteractive, optional `--essential-only` build without
  Volume 1 (TCK39.2), and synchronized Volume 0 / `docs/install-help.txt` docs.
- **2026-12-14** — Command 0.83.0 and corpus 0.163.0 (minor). Add `tam grow`
  source acquisition (`fetch`), integrity verification (`check-sources`),
  offline media packing (`pack-media`), and transient idol-host serving
  (`serve`) across Internet, local Ethernet SSH, and disconnected removable
  media (TCK39.1), plus synchronized Volume 0 and plain-text bootstrap docs.
- **2026-12-14** — Corpus 0.162.0 adds offline storage and connectivity
  help. The [installation plan](bear-swamp.md) owns the future guided
  Make workflow. Current command and development install behavior remain unchanged.
- **2026-12-14** — Command 0.82.0 retains the 0.7.27 recovery anchor and rejects older installations.
- **2026-12-13** — Command 0.81.0 (minor). Add HTML template system
  (`src/template.c`, top-level `templates/*.html`) for generated Guide views
  (`paths`, `path`, `hubs`, `topics`, `catalog`, `topic-guide`, `search`).
  Templates support `{{ var }}` (typed text/HTML), `{{#if}}`/`{{else}}`/`{{/if}}`,
  `{{! comments }}`, per-category path placeholders, visible passthrough for
  unknown placeholders, `$TAM_TEMPLATES_DIR` live override, and C fallback.
- **2026-12-12** — Command 0.80.4 (patch). Grow accepts the LuaJIT
  `session-owner.lua` that tam-twig 0.4.16 introduced, and still accepts
  `session-owner.py` from older pins. Fred chose the version.
- **2026-12-12** — Command 0.80.3 (patch). Grow reads the locked tam-pane
  version for dependency checks. From tam-pane 0.8.29 the compositor
  requires Mesa, libglvnd, libinput and DRM headers. Earlier pins also
  require wlroots and the Wayland server. See the [stage compatibility
  rules](../../arch/dependencies.md#grow-and-the-compositor).
- **2026-12-09:** Command 0.80.2 (patch). Packaging Tamlinux 0.7.25
  found three Grow gaps, fixed by agy in 2a8fed3, b3a61ec and c5f188f:
  `source-build.json` pins tam-alot 905b44a; `layout.lua` rewrites the
  `dir .. "/../share/tamlinux/` search path used by the LuaJIT ports of
  `tam-fleet`, `tam-settings-preserve`, `tam-theme-payload` and
  `tam-work`; `build.lua` installs libtam's `kms`, `keymap`,
  `tam-session` and `wire` libraries that tam-pane 0.7.59 links, with
  the build cache schema raised to v4. The bump lands after the fixes
  because they shipped without one.
- **2026-12-08:** Command 0.80.1 (patch). Removed all Python scripts
  (`grow/*.py`) and test probes (`tests/grow/*_probe.py`) from tam-bud,
  rewrote the Grow test suites in pure LuaJIT, dropped Grow's Python
  fallbacks for rebuilding pre-Lua cultivars (older releases roll back
  from retained stages), and added a `No Python` check to `check-repo.lua`.

- **2026-12-08:** Command 0.80.0 (minor). D303 moves the graphical
  session from tam-stem to tam-twig. Grow's session layout (session entry,
  tam-pane.lua loader, capture portal, menu default) now runs on whichever
  component tree installs `share/tamlinux/session`, tam-twig's commands get
  the same launcher rendering as tam-stem's, and the tam-bt-agent session
  drop-in is written after all units are merged. Older pins still build.

- **2026-12-07:** Command 0.79.8 (patch). Grow declares and preflights
  `ttf-jetbrains-mono` and `ttf-nerd-fonts-symbols-mono` in place of the
  232 MiB `ttf-jetbrains-mono-nerd` (private plan 69, F4).
- **2026-12-06:** Command 0.79.7 (patch). Prefer user-local
  `~/.local/share/doc/tamlinux/knowledge` (and `$XDG_DATA_HOME/doc/tamlinux/knowledge`)
  ahead of packaged `/usr/share/doc/tamlinux/knowledge` in `tam_find_knowledge_root()`,
  and delegate `ask.c` corpus discovery to it.

- **2026-12-05:** Command 0.79.6 (patch). Port the Grow engine and its
  C and Make entry points to LuaJIT. Keep the staged manifest format,
  root-bound plans, pending transactions, and retained rollback trees
  readable across the language change. Resolve the installed desktop
  battery from the cultivar's data directory during layout.

- **2026-12-05:** Command 0.79.5 (patch). `grow/verify.py` `unit_problems()`
  flagged optional rootstock user units (`tam-bt-agent.service`,
  `tam-fcitx5.service`) on bare-Arch installs where `/usr/bin/bt-agent` and
  `/usr/bin/fcitx5` are absent, even though those units guard themselves
  with `ConditionPathExists=`. `unit_problems()` now skips a missing
  rootstock `Exec*` program when the unit declares a positive
  `ConditionPathExists=` for that exact path, while still checking present
  non-executable files, negated conditions, and all cultivar programs.

- **2026-12-04:** Command 0.79.4 (patch). Grow left user units that
  components other than `tam-stem` install (`tam-ring-polkit.service`)
  under `/usr/lib/tamlinux/current/share/systemd/user`, where systemd
  never looks, so the product never started its PolicyKit agent.
  `grow/build.py` now moves them to `/usr/lib/systemd/user` after merging
  the component trees and adds each `WantedBy` target's
  `50-tamlinux-services.conf` `Wants=` drop-in, as `tam-stem` units get.
  `grow verify` reports units left under the cultivar prefix and units
  whose program is missing.

- **2026-12-04:** Command 0.79.3 (patch). Reject device paths that do not
  fit the disk inventory and protected-media checks.

- **2026-12-04:** Command 0.79.2 (patch). Fix `grow/main.py` live-root
  invocations of `grow/transaction.py`: stage a private root-owned plan
  and pass `--plan` for live installs, pass `--live-recovery` for live
  rollback and uninstall, and pass `-B` to all Python subprocesses so
  root runs never write `__pycache__` into retained cultivar trees.
- **2026-12-03:** Command 0.79.1 (patch). Declare `luajit` in
  `grow/arch-packages` and `grow/preflight.py` so bare-rootstock Grow
  builds have `luajit` for corpus assembly.
- **2026-12-03:** Command 0.79.0 (minor). Add `tam chop` (`grow/chop.py`
  and `grow/arch-rootstock`) to plan and execute Arch rootstock stump
  cuts safely (dry run by default, safety floor, optional `--self` and
  `--archive-user-config`).
- **2026-12-03:** Command 0.78.3 (patch). Grow registers tam-last as a
  terminal provider and treats Foot as optional.
- **2026-12-03:** Command 0.78.2 (patch). Keep retired provider tools out of
  the installed Grow payload and advertise the Arch rootstock in inspection.

- **2026-12-03:** Command 0.78.1 (patch). Use one libtam source pin for
  the bootstrap and corpus validation.

- **2026-12-03:** Command 0.78.0 (minor). Use libtam-render for HTML in the
  pager and piped output. Remove the experimental build and environment
  switches. The reader owns fold boxes, shell sandbox rows, compact tables,
  Guide metadata, and the plain-text footer. Manual lookup notices follow
  their result tables in the generated HTML.
- **2026-12-03:** Command 0.77.0 (minor). Add the experimental retained HTML
  pager for Guide and streamed HTML pages. Build with `RETAINED_HTML=1`
  against libtam 0.23.0 and select it with `TAM_HTML_RENDERER=retained`.
  The default and pages with folds or sandboxes use the legacy renderer.
- **2026-12-02:** Command 0.76.7 (patch). Share reader URI helpers and pinned source snapshots across bootstrap and Grow.
 
- **2026-12-02:** Command 0.76.6 (patch). Validate native clipboard artifacts in Twig deliveries and retire the corresponding native package prerequisite.
- **2026-12-02:** Command 0.76.5 (patch). Resolve tam-twig and historical tam-dock pins in the source installer.
- **2026-12-02:** Command 0.76.4 (patch): Declare `wl-clipboard` in `grow/arch-packages` and verify `wl-copy`/`wl-paste` in `grow/preflight.py`.
- **2026-12-02:** Command 0.76.3 (patch): Install the Guide knowledge corpus under `/usr/share/doc/tamlinux/knowledge` and stage `libtam-dbus` in `grow/build.py`.
- **2026-12-01:** Command 0.74.1 (patch): Treat Release as unavailable until tam-bud has a Run branch.
- **2026-12-01:** Command 0.75.0 (minor): Migrate the scion grow/build/preflight/transaction/verify/layout engine and rootstock tools into `tam-bud/grow/`, wire `tam grow`, `tam install`, and `tam rollback` to `bin/tam-grow`, and drop Quickshell runtime requirements.
- **2026-12-02:** Command 0.76.1 (patch): Drop the Hyprland, hyprbars, and hypridle requirements from Northern Torch grow preflight and runtime verification.
- **2026-12-02:** Command 0.76.0 (minor): Rewrite `tam wipe` in C (`src/wipe.c`), add bare `tam grow` install flow and `--cultivar <name|version>` (removing standalone `bin/tam-wipe` and `bin/tam-grow`), merge `tam-hardware` and `tam inspect` into `tam look`, integrate pure-C `tam start`, and remove standalone `hi`, `start`, and `tam-hardware`.
- **2026-12-01:** Command 0.74.0 (minor): Move the command to tam-bud and build the Guide from two volumes.

- **2026-11-30:** Corpus 0.146.0 (minor): add the timekeeping series: the quartz-crystal glossary entry, the quartz-clock teaching page (piezoelectric resonance to seconds and gigahertz), the system-time teaching page (RTC, system clock, time zones, NTP correction), and the earth-timekeeping teaching page (zones, date line, seasons, day-length change, tides, calendars), with hub rows and cross-links. Command version unchanged.
- **2026-11-30:** Corpus 0.145.0 (minor): add the ATA (Advanced Technology Attachment) glossary page with novice/learner/expert sections, an A hub row, and Learn more links to SATA and ATA Secure Erase. Command version unchanged.
- **2026-11-30:** Corpus 0.144.1 (patch): expand bare-acronym glossary
  titles to MPFR (Multiple Precision Floating-Point Reliable Library) and
  MPC (GNU Multiple Precision Complex Library), per their manuals, with
  matching M hub rows. Other W167 pages audited: bc already parenthesised;
  GCalc, KNumber, libqalculate and libquadmath are proper names, unchanged.
  Command version unchanged.
- **2026-11-30:** Corpus 0.144.0 (minor): Math libraries on Linux.
  Eight glossary pages (GMP, MPFR, MPC, libquadmath, GNU bc, libqalculate,
  GCalc, KNumber), the math-libraries teaching page in
  programming/numeric/, and numeric cross-links. Command version unchanged.
- **2026-11-30:** Corpus 0.143.0 (minor): glossary page for NIST SP 800-88
  (Guidelines for Media Sanitization), linked from the N letter hub, the NIST
  glossary entry and Media sanitisation. Command version unchanged.
- **2026-11-30:** Corpus 0.142.0 (minor): Security > Media sanitisation series
  capturing Muse notes on NIST SP 800-88 Rev. 2 Clear/Purge/Destroy, IEEE 2883
  techniques, certificates, USB erase workflow, tools (Blancco/Compudopt,
  KillDisk, ShredOS/Linux; not DBAN), traps, and wording. TCK38. Canonical home
  is `security/media-sanitization/`; Compudopt named only as the Blancco
  example. Command version unchanged by this corpus change.
- **2026-11-30:** Command 0.73.0 (minor) adds offline `tam wipe` with native NVMe and SATA sanitization backends, scoped drive approval, and text and JSON evidence. The production approval list is empty pending qualification. Corpus version unchanged by this feature.

- **2026-11-30:** Command 0.72.3 (patch): libtam P04 consumer migration. Every strtol/strtoul/atoi/atol in src/ goes through src/num.h (num_field, num_ufield, num_lead, num_hex2) on libtam's tam_parse: corpus index columns, fold and sandbox link IDs, page attributes (colspan, rows, size, exit, after), Arch Wiki, tldr and man offsets, Info tag-table offsets, percent escapes, the Ollama port and HTTP status, PKEXEC_UID, COLUMNS and the sandbox head -n. Whole fields no longer accept a numeric prefix with trailing text (an attribute of 2x was read as 2; now it falls back to its default). Corpus version unchanged.
- **2026-11-30:** Command 0.72.2 (patch): libtam P08 consumer migration. `tam_cells_next` in src/display.c steps by extended grapheme cluster (`tam_uni_grapheme_next`) and sizes each with `tam_uni_cluster_width` instead of `mbrtowc` + `wcwidth`, so flags, ZWJ emoji and combining accents measure and move as one unit, independent of the locale. Controls and invalid bytes stay one-cell U+FFFD steps of their own (CR and LF remain two steps). Render golden tests/render/clusters pins table alignment. Corpus version unchanged.
- **2026-11-30:** Command 0.72.1 (patch): build against libtam 0.20.7 and pin it in source-build.json (047afbb). The build now refuses an older libtam (pkg-config floor and a TAM_VERSION guard in src/tam.c). `make test-command` passes against 0.20.7, as it did against 0.15.2. tam-upgrade still accepts pins from libtam 0.8.0 so older tam commits remain installable. Corpus version unchanged. Recorded in libtam work/W36.
- **2026-11-28:** Corpus 0.140.2 (patch): the developer asked that the
  knowledge corpus say Tamlinux is trialing its own `tam-pane` compositor
  under Northern Torch. Following `plans/P33-northern-torch.md`, the corpus
  now distinguishes the completed bring-up and helper-replacement work from
  open fleet acceptance and the default switch. Hyprland remains the current
  default and independent recovery session; Hyprland removal follows the
  default switch. Sway and wlroots remain outside the plan. Command version
  0.72.0 is unchanged.
- **2026-11-28:** Corpus 0.140.1 (patch): expand the SFNT glossary title and
  breadcrumb to "SFNT (Scalable Font)" and carry the expansion in the summary
  and keywords so Search finds the full name. RFC 8081 calls SFNT the
  table-based "scalable font" format; the older "spline font" gloss also
  appears in font references. Command version 0.72.0 is unchanged.
- **2026-11-28:** Corpus 0.140.0 (minor): the developer asked for a typography
  series in the knowledge corpus from the first marks to research-level
  practice, with font formats, Linux kernel fonts, foundries, printing history,
  writing systems and glossary coverage. He chose Desktop > Typography, major
  writing families plus a worldwide reference catalogue, and three linked
  paths. This is corpus content only; command version, stage promotion and
  installation remain developer-directed.
- **2026-11-26:** Corpus 0.139.1 (patch): Tamlinux's C compile standard is now
  C17. Build flags across the bespoke C repositories use `-std=c17`, with
  `-std=gnu17` in libtam's header check, and current docs and corpus pages
  state C17 for Tamlinux's own code. The C11 teaching page, glossary entry,
  `c11` topic and `c11-systems` path stay as lessons about that edition.
  This is a corpus correction; command version is unchanged here.
- **2026-11-26:** Command 0.72.0 (minor): `tam:paths` opens with the approved
  friendly introduction, an in-page menu linking to every indexed path and
  fixed category sections in the authored order. A path summary and its detail
  view show the outcome, prerequisites and time projected from the path page,
  with prerequisite links retargeted to `tam:path?id=…`. The reader loads
  `category`, `order`, `outcome`, `prerequisites` and `time` as five columns
  appended after `skills` in `index.paths.tsv`; a six-column projection from an
  older corpus still loads with empty presentation fields. Corpus version
  0.139.0 changes with it.
- **2026-11-26:** Corpus 0.139.0 (minor): every goal path declares
  `path-category` (one of the seven fixed categories) and a positive
  `path-order`, unique within its category. `build-index.py` projects each
  page's opening Outcome, Prerequisites and Time into `index.paths.tsv` after
  the existing `skills` column, rewriting links to path pages as `tam:path`
  URLs, and sorts path rows by category then order. The build rejects unknown
  categories and non-positive or duplicate orders. The Guide hub uses the
  approved introduction; command version 0.72.0 changes with it.
- **2026-11-26:** Command 0.71.1 (patch): move onto libtam 0.14.0 and pin it in source-build.json (d8089e9). `tam inspect --json` escapes host strings and the package/privilege arrays (and no longer steps before an empty token). The browser opener is `tam_spawn_detached` (no descriptors leak to the browser), the foreground runner is `tam_run_foreground_opts` with the terminal as stdin when stdin is a pipe (Ctrl+C reaches only the program; a death by signal now reads as exit status 128+N), PATH lookup is `tam_which`, stdin is read with `tam_fd_read_all`, and startup uses `tam_install_guard` and `tam_locale_init`. tam's `tam_render_html`/`tam_render_man_html` (a real clash with libtam-render), `tam_pager_run`/`tam_pager_screen_*`, `tam_display_*` and `tam_buf_*` become `tam_doc_render_*`, `tam_reader_*`, `tam_cells_*` and `tam_tbuf_*`, and the display, pager and render headers use TAM_CMD_ guards. Corpus version unchanged.
- **2026-11-26:** Corpus 0.138.0 (minor): every goal path opens with
  an outcome, exact prerequisite links or the words `none beyond reading`,
  and a time derived from its stage count (30, 40, 50 or 60 minutes).
  One `If you're stuck` note per path points to `tam man`, the manuals
  page, `tam help` and `tam search -- <term>`. Every checkpoint answer
  states the expected sandbox state, using an explicit no-sandbox line
  where the stage has no simulation. `validate_path_pages` checks all of
  these, including prerequisite link targets and the time mapping; the
  path template and corpus pedagogy document the contract. Command
  version 0.71.0 is unchanged.
- **2026-11-26:** Command 0.71.0 (minor): search reads a build-time term projection with CLI-aware tokenisation (flags, dotted IDs, versions, paths and hyphenated IDs), honours authored boost/exclude metadata, and accepts `--` so a query can name a flag such as `--pipe` or `-h`. `tam_index_load()` zeroes new entry slots so the projection fields are safe. Corpus version 0.137.0 changes with it.
- **2026-11-26:** Corpus 0.137.0 (minor): derive `index.search.tsv` and `index.anchors.tsv` from page HTML sections, headings and anchors. The build validates `search-boost` and `search-exclude` against page terms and rejects same-page fragments whose anchor does not exist and cross-page fragments the reader cannot resolve. Command version 0.71.0 changes with it.
- **2026-11-26:** Command 0.70.0 (minor): `tam show` resolves a page's `topic` stable ID before guide-path suffixes. Ambiguous exact matches keep the existing choices view; a genuine stable-ID miss exits 3 with a search suggestion, while an ordinary path miss still exits 1. Corpus version 0.136.0 changes with it.
- **2026-11-26:** Corpus 0.136.0 (minor): require `topic` and `summary` as the canonical stable ID and authored one-line description. Build and lint reject missing, empty, duplicate, multi-line or overlong values, and the 13 pages over 160 characters were shortened. Command version 0.70.0 changes with it.
- **2026-11-26:** Command 0.69.9 (patch): build against libtam 0.11.0 and pin it in source-build.json (6ba1b5b). libtam now provides `tam_utf8_prev`, so `src/utf8.h`, whose static definition clashed with it, is removed; pager input, pager search and the sandbox use libtam's, which steps back one byte over an invalid sequence instead of over every continuation byte. Corpus version unchanged.
- **2026-11-26:** Corpus 0.135.1 (patch): soften the RCS encryption-default sentence on the RCS and IMS teaching page. Fred chose the conservative wording: the cited GSMA sources support UP_4.0 and RCC.16 MLS/HPKE but not a default-on requirement, so the page now says the specifications define the mechanism and scope, not whether a carrier or client enables encryption by default. The person-to-person scope and rollout caveat remain. Command version 0.69.8 is unchanged.
- **2026-11-26:** Command 0.69.8 (patch): build against libtam 0.10.0 and pin it in source-build.json (d3fb287). tam_fs_read replaces tam_fs_read_file; reads of /proc now return their contents, so the /proc/1/comm init fallback works. The tam page check in tests/run.sh accepts "Make target" after corpus ec4d9ca reworded the page. Corpus version unchanged.
- **2026-11-26:** Corpus 0.135.0 (minor): add the Hardware / Lifecycle and environment curriculum: a hub, eight three-level teaching pages, a five-stage `hardware-lifecycle` goal path, Computer materials as stage 4 of From atoms to bits, 29 new glossary pages for materials and environmental standards, a revision of ISO/IEC 21031, 26 bibliography sources and `lifecycle.*` skills. Standards are sorted by the question they answer; ENERGY STAR certifies named product categories, ISO/IEC 21031 is disclosure without a threshold, and RoHS does not ban all brominated flame retardants. The command is outside this corpus change; its separate 0.69.8 bump is recorded alongside.
- **2026-11-26:** Corpus 0.134.1 (patch): expand the GHASH glossary title to "GHASH (Galois Hash)" and repeat the full title in the breadcrumb. The summary and keywords also carry the expansion. NIST SP 800-38D describes the GCM hash function over a binary Galois field, and cryptographic references name it the Galois hash. Command version 0.69.7 is unchanged.
- **2026-11-26:** Corpus 0.134.0 (minor): extend the quality review across the knowledge corpus. Add the ten approved glossary pages for IP (Internet Protocol), UI (User Interface), Unit interval, Core network, Capability discovery, Mobile paging, D-Bus, Direct-to-device, Measurement and Interoperability. Retarget or remove 104 wrong-sense links, including generic UI to the user-interface or unit-interval page, protocol-sense IP to the protocol page and D-Bus to its own page; keep electrical Current links and hardware Bus links. Add 611 conservative first-use links across 342 pages, skipping navigation, code, sample output, metaphors and later mentions. The unverified RCS encryption-default claim stays in place. Command version 0.69.7 is unchanged.
- **2026-11-25:** Corpus 0.133.2 (patch): pilot the corpus quality review on the fourteen Systems / Mobile communications texting pages. Read all pilot pages and a corpus-wide link inventory; found no wrong-sense glossary links in the pilot, added conservative first-use links to existing glossary pages, corrected confusing or inaccurate wording and one spelling error, and left the unverified RCS encryption-default claim in place. New glossary pages await an approved shortlist. Command version 0.69.7 is unchanged.
- **2026-11-25:** Corpus 0.133.1 (patch): standardize 107 glossary acronym titles from `Acronym - Meaning` to `Acronym (Meaning)` and repeat each full title in its breadcrumb. A scripted audit checked every glossary title and breadcrumb; the generated glossary hubs and corpus indexes are refreshed. Command version 0.69.7 is unchanged.
- **2026-11-25:** Corpus 0.133.0 (minor): add the Systems / Mobile communications texting curriculum: a subject hub, a texting subhub, twelve teaching pages with Novice, Learner and Expert sections, a six-stage goal path, glossary entries for SMS, MMS, RCS and the practical full set of cellular, identity, transport, encryption and anti-abuse terms, 28 bibliography sources and the `texting.*` skill cells. Teaching examples use labelled sandboxes with sample output; no phone service, SIM or messaging app is configured. Command version 0.69.7 is unchanged.
- **2026-11-25:** Corpus 0.132.0 (minor): add the Networking / Email curriculum: a subject hub, ten teaching pages with Novice, Learner and Expert sections, a five-stage goal path, glossary entries for the requested mail protocols and the practical full set of DNS, identity, transport-security and anti-spam standards, 24 bibliography sources and the `mail.*` skill cells. Teaching examples use labelled sandboxes with sample output; no mail software is installed. The MX mail-exchange entry is distinct from MX Linux, and `whatis` resolves the requested names at this corpus version. Command version 0.69.7 is unchanged.
- **2026-11-25:** Corpus 0.131.1 (patch): expand the OLAP glossary title to "OLAP (Online Analytical Processing)" and repeat the full title in the breadcrumb. The summary and keywords also carry the expansion. Command version 0.69.7 is unchanged.
- **2026-11-25:** Corpus 0.131.0 (minor): add a glossary page for OAuth, covering its history and the difference between OAuth 1.0 and OAuth 2.0, and link existing OAuth mentions to it. OAuth is an authorization framework; OIDC supplies authentication on top. Command version 0.69.7 is unchanged.
- **2026-11-25:** Corpus 0.130.2 (patch): expand the OLTP glossary title to "OLTP (Online Transaction Processing)" and explain Online, Transaction and Processing at all three levels. The intro also states that O and L form Online, T is Transaction and P is Processing. Command version 0.69.7 is unchanged.
- **2026-11-25:** Corpus 0.130.1 (patch): expand the ACID glossary title to "ACID (Atomicity, Consistency, Isolation, Durability)" and explain what each letter stands for in the novice, learner and expert sections. Command version 0.69.7 is unchanged.
- **2026-11-25:** Corpus 0.130.0 (minor): add glossary entries for SQLite, PostgreSQL and MySQL, link them from their teaching pages, and verify that the pager's `w` / `whatis:` prompt resolves each name to its own glossary entry. Command version 0.69.7 is unchanged.
- **2026-11-25:** Corpus 0.129.0 (minor): add the Programming / Databases and data storage curriculum: hub, ten three-level pages, five-stage goal path, thirty glossary entries, twelve bibliography sources and `data.*` skills. All teaching examples are sandboxes with sample output labelled as simulated; no database software is installed. Command version 0.69.7 is unchanged.
- **2026-11-24:** Command 0.69.7 (patch): clear transient status notices such as `Quiz 1/2 revealed` when the attention line, selection or page changes, so expanding an answer or showing an aside does not leave a stale notice after the reader moves. A notice written by the same key is kept. Add a fold regression test.
- **2026-11-24:** Command 0.69.6 (patch): clear `Path = ...` as soon as the attention line, selection or page changes, so the status row reports the new location or the newly selected link destination instead of a stale address. Draw a selected link's destination with the same selected-link styling used on the page, including its reverse background, so the status row visibly belongs to the highlighted link. Update the manual wording and PTY tests.
- **2026-11-24:** Command 0.69.5 (patch): remove everything above the topic table on `tam:topics` — the `Topics A to Z` title heading and the three-line instructions paragraph — and open with the breadcrumb, line Lb and the `Topic` / `Covers` table header. As on `tam:paths`, the generated view injects `tam_level_lines()` itself so the table has the same blank separator as depth-prepared Guide pages. The page title and level links stay unchanged.
- **2026-11-24:** Command 0.69.4 (patch): render `tam:paths` as the breadcrumb, line Lb, and `Choose your own learning adventure` before the path groups, removing the `Learn step by step` title heading that repeated the breadcrumb and the period from the intro. Injecting `tam_level_lines()` directly gives the generated view the same blank separator as depth-prepared Guide pages.
- **2026-11-24:** Command 0.69.3 (patch): render `tam:hubs` as the breadcrumb, a closed first-time aside labelled `You may want to know... (-> to show)` and the two subject groups, with no title `<h1>` that repeats the breadcrumb. Route the generated view through the fold renderer so readers can open and close the intro in the pager.
- **2026-11-24:** Command 0.69.2 (patch): show line Lb (the current lens) on every Guide page, emitting it after the breadcrumb when a page has no title `<h1>`, so the welcome page keeps a lens line above its first paragraph.
- **2026-11-24:** Command 0.69.1 (patch): simplify the `tam:paths` intro to "Choose your own learning adventure." and remove the Start and Overview links from each path line; the named path detail page keeps its own Start this path and Path overview and practice links.
- **2026-11-24:** Command 0.69.0 (minor): redesign `tam:hubs` as eight root subject homes in two groups, require hub kind, and add an aside explaining hubs, paths and topics.
- **2026-11-24:** Corpus 0.120.1 (patch): revise the Guide index second grouping, add Browse topics, rename the systems hub to Systems and administration, and update its breadcrumbs.
- **2026-11-23:** Command 0.68.29 (patch): retire R1 step 4 follow-up by auditing remaining UTF-8/key-helper candidates; consolidate prev-codepoint backward scans in pager search/input/sandbox with no behavior change; document non-safe candidates.
- **2026-11-23:** Command 0.68.28 (patch): retire R1 step 1 follow-up by consolidating breadcrumb/location href classification and external scheme error-message parsing with characterization tests and no behavior change.
- **2026-11-23:** Command 0.68.27 (patch): characterize CLI view aliases and consolidate explain topics alias check (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.26 (patch): bump command version for B6 history-stack fix and verify with build and command tests.
- **2026-11-23:** Command 0.68.25 (patch): accept `fold=` in depth split and add characterization tests for depth/fold/path query params (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.24 (patch): add `tam_addr_bare_path` and use it in pager next-name resolution (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.23 (patch): reuse `tam_utf8_decode` in pager draw status truncation (R1 step 4 follow-up).
- **2026-11-23:** Command 0.68.22 (patch): reuse `tam_utf8_decode` for sandbox input forward/delete cursor movement (R1 step 4 follow-up).
- **2026-11-23:** Command 0.68.21 (patch): add `tam_addr_has_page_prefix` and use it in pager address display (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.20 (patch): use `tam_addr_strip_page_prefix` in pager nav next-name resolution (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.19 (patch): add `tam_addr_is_prompt` and use it in pager prompt action dispatch (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.18 (patch): use `tam_addr_strip_page_prefix` in `is_help_page` pager navigation (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.17 (patch): centralize page: prefix stripping. Add `tam_addr_strip_page_prefix` and use it in address loading and CLI page normalization (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.16 (patch): centralize CLI view aliases. Add `tam_addr_cli_alias` for bare topics/hubs/paths and use it in `src/tam.c` (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.15 (patch): centralize action id parsing. Add `tam_addr_fold_id` and `tam_addr_sandbox_id` helpers and use them in pager navigation (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.14 (patch): deduplicate pager CSI parsing. Extract shared `read_csi_seq` for sandbox and main pager escape-sequence reading (R1 step 4 pilot).
- **2026-11-23:** Command 0.68.13 (patch): remove lens_href wrapper. Use `tam_addr_takes_lens` directly in pager code (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.12 (patch): use shared level URL helper in CLI. Replace manual level query injection in `src/tam.c` with `tam_href_put_level` (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.11 (patch): share query param take/remove. Add `tam_addr_take_param` in `src/address.c` and use it from `src/depth.c` and `src/fold.c` (R1 step 1 follow-up).
- **2026-11-23:** Command 0.68.10 (patch): centralize address route descriptors. Drive address kind, lens eligibility, and route loading from one descriptor table in `src/address.c` (R1 step 1).
- **2026-11-23:** Command 0.68.9 (patch): add sorted index path lookup table. Build a case-insensitive path-sorted view over index entries and use it for `tam_index_lookup_path`, preserving first-entry behavior (R1 step 3).
- **2026-11-23:** Command 0.68.8 (patch): deduplicate pager nav snapshot/push/traverse helpers. Share nav_state_free/nav_stack_clear/nav_stack_push/nav_traverse and consolidate history/forward cleanup paths (R1 step 2).
- **2026-11-23:** Command 0.68.7 (patch): harden ask HTTP read loop with one monotonic deadline and response size cap. Distinguish incomplete/timeout, oversized, and complete responses (R1).
- **2026-11-23:** Command 0.68.6 (patch): guard empty-row memcmp in pager screen diff. Skip memcmp when row length is zero to avoid undefined behavior on null row pointers.
- **2026-11-23:** Command 0.68.5 (patch): harden pager history/link realloc paths. Build nav snapshots before incrementing history/forward counts, check realloc/strdup failures, and fail callers cleanly; guard link-building realloc failures in `pager_links.c`.
- **2026-11-23:** Command 0.68.4 (patch): fix B2 `tam where` ownership and B3 Guide Search address parsing. B2 checks manifest entries and requires existence/canonical-path evidence for cultivar prefix matches; B3 removes `://`-anywhere external classification and uses shared `tam_addr_param` for search query decoding.
- **2026-11-23:** Command 0.68.3 (patch): fix B5 catalog level option. Add `tam:catalog` to `tam_addr_takes_lens` so `--level` applies to catalog views; add regression test for flag/param equivalence and explicit level preservation.
- **2026-11-23:** Command 0.68.2 (patch): fix B4 pager reflow same-href link selection. In `pager_reflow`, restore the selected link by ID first, then fall back to the href match closest to the old link's logical position; add a PTY resize regression test.
- **2026-11-23:** Command 0.68.1 (patch): fix B1 source-upgrade libtam pin. Pin `source-build.json` to libtam 0.8.0 (`725dd1f848e47`) and reject schema 1 source-build manifests that pin libtam below 0.8.0 in `tam-upgrade` `source_build_manifest()`.
- **2026-11-23:** Command 0.68.0 (minor): split the two lists that shared the `topics` name. `tam:topics` and `tam explain topics` now present the same complete Topics A to Z catalog in the pager and in plain text; the eight subject hubs moved to `tam:hubs` with `Browse hubs` / `Subject Hubs in Your Tamlinux User Guide` wording, and `tam show hubs` is its shorthand. Corpus 0.108.2 (patch) repoints the guide index and Help links to `tam:hubs` and labels `tam:topics` links as Topics A to Z.
- **2026-11-23:** Command 0.67.10 (patch): move the 28-link `All`/A–Z/`0-9` jump bar from the top of the Arch Wiki and tldr index pages to below the page list and pagination, before the footer, so page links come first in reading order and pager link numbering. Landing pages keep their own navigation aids.
- **2026-11-23:** Command 0.67.9 (patch): keep `knowledge/tldr` in `$(DATADIR)/tldr` on direct user-prefix `make install` and `make install-corpus` (when `DESTDIR` is empty, while staged cultivar builds with `DESTDIR` still split `tldr` via `install-tldr`), and fall back to `/usr/share/doc/tamlinux/tldr` in `tam_find_tldr_root()` when `TAM_DOC_DIR` is unset.

- **2026-11-20:** Command 0.67.8 (patch): remove retired `BUNDLE` manifest parsing and pre-0.6.37 `/usr/lib/tamlinux/source/current` and `/var/lib/tamlinux/source/active.json` fallbacks; retain unified `VERSION` and `/usr/lib/tamlinux/current` identity and ownership resolution.

- **2026-11-20:** Command 0.67.7 (patch) uses the WHATWG named character reference table, bounds numeric decoding, and normalizes manual source encoding before groff generates HTML. Manual cache format 2 replaces previously misencoded output.

- **2026-11-20:** Command 0.67.6 (patch) renders the named HTML bullet entity as an ASCII asterisk.

- **2026-11-20:** Command 0.67.5 (patch) links HTTP and HTTPS URLs in manual text before line wrapping and preserves explicit links.

- **2026-11-20:** Command 0.67.4 (patch) puts a first-time aside at the top of the tldr index and shows the command range for each populated letter.

- **2026-11-20:** Command 0.67.3 (patch) shares exact-match precedence across guide lookup and search. Page names outrank shared keywords, and ambiguous `tam show` lookups offer a ranked topic guide.

- **2026-11-20:** Command 0.67.2 (patch): replace the Info directory introduction with an expandable aside and a Man pages link.

- **2026-11-20:** Command 0.67.1 (patch): discover Info manuals and their guide link under `/usr/share/info` by default, retaining explicit documentation root and INFOPATH overrides.

- **2026-11-19:** Command 0.67.0 (minor): Add `/usr/share/doc/tamlinux` bud doc fallback and `grow`, `rollback`, `uninstall [--self]`, and `run` subcommands for non-pacman `tam-bud` and the unified `/usr/lib/tamlinux/` cultivar layout.
- **2026-11-19:** Command 0.66.0 (minor) drops `tam-bundle` calls: switches the startup pending-install guard to `tam_install_pending()` from `libtam` 0.8.0, resolves `tam where PATH` directly against Tamlinux cultivar paths and active manifests before falling back to the native package manager, and adds `VERSION` and `TAM_CULTIVAR_ROOT` support to cultivar identity.
- **2026-11-19:** Command 0.65.4 (patch) cleans up the Man pages landing: section numbers are no longer links, the breadcrumb is Guide > Man pages, the header is Man Pages, and the intro, subsection note and starting points are removed.
- **2026-11-19:** Command 0.65.3 (patch) shows how to run commands and close the sandbox. Goals appear as checkboxes that mark completion. Corpus 0.100.5 (patch) capitalizes the Hello World goal.

- **2026-11-19:** Command 0.65.2 (patch) keeps the expanded sandbox frame visible when it fits and displays “Playing in sandbox -- Esc to close” in the status row.

- **2026-11-19:** Command 0.65.1 (patch) labels the closed control `[+] Sandbox: <title> (-> to try)`.

- **2026-11-19:** Command 0.65.0 (minor): shell sandboxes start collapsed. Enter or Right Arrow opens the sandbox and focuses its prompt. The attention line follows the live input through output and resize. The terminal shows a blinking underline where supported, and closing returns focus to the title while preserving progress. Pipe output shows the exercise as static text.
- **2026-11-19:** Corpus 0.100.3 (patch): updated practice prompts and navigation help for collapsible sandboxes, and named the first shell exercise “First Hello, world! command.”

- **2026-11-18:** Command 0.64.1 (patch): added `wait_for_return_key()` in `src/pager_nav.c` after `tam:start` exits 0 so command output printed to the normal screen (such as `tam-boot`) stays visible until the user presses a key before `pager_resume()`.
- **2026-11-18:** Command 0.64.0 (minor): added `tam:start` (`TAM_ADDR_ACTION`) in `src/address.c`, `src/pager_nav.c`, and `src/external.c` (`tam_run_foreground_command`) so activating a `tam:start` link suspends the pager, runs `tam-start` in the foreground on the controlling terminal, and resumes the pager on exit with status feedback.
- **2026-11-18:** Command 0.63.2 (patch): moved the `Rev <N> Last updated ...` stamp to the right side of the second-to-bottom footer row (`footer2`, dim on the footer background) and repurposed the always-reserved (when `height >= 5`) third-from-bottom row as a dedicated status line with the footer tint background for link destinations, transient notices, pending external link confirmations, and `Path = ...` (`=`) (`src/pager_draw.c`).
- **2026-11-18:** Command 0.63.1 (patch): changed shell sandbox activation to a two-step `[Open sandbox]` (`tam:sandbox:<id>`) link on the bottom border (`src/render.c`, `src/pager_nav.c`, `src/pager_links.c`, `src/pager_draw.c`, `src/address.c`) so scrolling never auto-activates; `Enter`/`Right Arrow` activates and `Esc`/`Left Arrow` (at column 0) exits.
- **2026-11-18:** Command 0.63.0 (minor): added interactive, purely simulated shell sandboxes (`<tam-sandbox>`, `<tam-fs>`, `<tam-cmd>`, `<tam-hint>`, `<tam-fallback>`, `<tam-init>`) in `src/sandbox.c`, `src/render.c`, and the pager (`src/pager_nav.c`, `src/pager_input.c`, `src/pager_draw.c`), with distinct background/foreground colors, lesson-aware user token highlighting (commands, flags/options, paths, pipes/operators, variables), attention-row activation, and `Esc` / `Left Arrow` (at column 0) exit.
- **2026-11-18:** Command 0.62.1 (patch): added `install-archwiki` to `Makefile` (invoked by `make install` when `DESTDIR` is empty) to ensure `arch-wiki-docs` and `arch-wiki-lite` are installed and generate streamlined HTML in `$(PREFIX)/share/doc/arch-wiki/tam/`; updated `src/documentation.c` (`tam_documentation_root`) to check `$XDG_DATA_HOME/doc/arch-wiki/tam` / `~/.local/share/doc/arch-wiki/tam` ahead of `TAM_DOCDIR` when `TAM_DOC_DIR` is unset.

- **2026-11-18:** Command 0.62.0 (minor): added `tools/build-archwiki-tam.py` and `patches/arch-wiki-docs/` to pre-process `arch-wiki-docs` and `arch-wiki-lite` into compact `tam`-pager HTML under `/usr/share/doc/arch-wiki/tam/` with smart link resolution and `tam:archwiki:broken` fallback; updated `src/documentation.c`, `src/archwiki.c`, and `src/archwiki.h` to prefer `arch-wiki/tam/` (falling back to `arch-wiki/html/en/`), support subpage slugs, render `tam:archwiki:broken`, and rewrite `https://man.archlinux.org/man/...` links to `man:` when the man page exists locally.

- **2026-11-18:** Command 0.61.4 (patch) and corpus 0.96.2 (patch): swapped pager keys `g` ("get guidance", opens/closes `help/index.html` alongside `?`) and `h` ("hop home", jumps to `index.html` alongside backtick), updated the status row hint to `g Guidance`, and updated all references in `man/tam.1`, `README`, tests, and the knowledge corpus.

- **2026-11-18:** Command 0.61.3 (patch): development builds read the active native bundle’s cultivar and version before falling back to legacy per-user metadata. Packaged and relocatable builds retain their existing bundle selection.

- **2026-11-17:** Command 0.61.2 (patch) and corpus 0.96.1 (patch): the retired `~/.local/dev` prefix is gone. Development builds use `~/.local`, with executables in `~/.local/bin` and libraries in `~/.local/lib`; every released Tamlinux version installs to `/usr/bin` and `/usr/lib`. `bin/tam-upgrade` now builds and switches source generations under `~/.local/opt/tam` (receipts stay in `~/.local/state/tam-upgrade`), so `tam upgrade --apply` and `tam switch` share the development prefix. The manual, README, tests, upgrade plan and developer-loop steps name the same paths, and the corpus development pages and glossary examples do too. A pre-existing `~/.local/bin/tam` from `make install` is an unowned endpoint: remove it with `make uninstall PREFIX=$HOME/.local` before the first source switch.

- **2026-11-17:** Command 0.61.1 (patch): the revision stamp is pager chrome, not page text. `tam_depth_prepare()` reports `Rev N Last updated ...` in `tam_depth_info_t.revision` instead of injecting a `<p>`; `tam_document_t.revision` carries it; the pager draws it dim and right-aligned on the row above the two footers, and `content_rows()` reserves that row so the page line total and the attention line exclude it. `tam_document_text()` still prints the stamp once for `--pipe`, the corpus build, and `tests/guide.sh`.

- **2026-11-16:** Command 0.61.0 (minor): native format-2 identity; optional host documentation beneath `/usr/share/doc`; data-doc-source and data-doc-missing corpus markup. Corpus 0.95.0 supplies the availability messages. See [optional documentation](optional-documentation.md).

- **2026-11-15:** Command 0.60.2 (patch): Remove the injected `Arch Wiki index · Guide index` line from `tam_archwiki_load` in `src/archwiki.c` so the top breadcrumb row stands alone.

- **2026-11-15:** Command 0.60.1 (patch): Move Starting points above `Open an Arch Wiki page` as a two-column `<table>` and remove `Browse by letter:` text from `append_az_bar` in `src/archwiki.c`.
- **2026-11-15:** Command 0.60.0 (minor): Add offline Arch Wiki subsystem (`src/archwiki.c`, `src/archwiki.h`, `bin/tam-archwiki`) supporting `tam archwiki`, `archwiki:PAGE`, and `tam:archwiki*` views with HTML body extraction, link rewriting, A–Z browsing, and keyword search over `arch-wiki-docs` (`/usr/share/doc/arch-wiki/html/en` or `$TAM_ARCHWIKI_DIR`).

- **2026-11-15:** Command 0.59.13 (patch): Emit `<tam-box class="tight">` for expanded folds that have a preceding summary in `src/fold.c` and suppress the blank line before `tight` boxes in `layout_document` (`src/render.c`) so opened answers sit directly below their question.
- **2026-11-15:** Command 0.59.14 (patch): Do not set `tight_next` on `<section>` in `src/render.c` so `<p>` and heading elements render with one blank line before (unless first) and after (unless last); extend `B_HEAD` tag parsing from `h1`–`h3` to `h1`–`h6`; ignore blank separator lines when checking single-line `B_META` right-alignment in `layout_box`.
- **2026-11-15:** Command 0.59.12 (patch): Omit the blank line between `<summary>` and the closed `[+]` toggle in `src/fold.c`, omit extra blank lines at `<section>` boundaries and after `B_META` (`Showing <level> text`) lines, and right-align `Showing <level> text` inside `<tam-box>` to the box's content width rather than the full terminal width in `src/render.c`.
- **2026-11-15:** Command 0.59.11 (patch): Wrap all expanded interactive folds (`<details>` questions, answers, model answers, hints, solutions as well as `<aside class="first-time">`) in `<tam-box>...</tam-box>` in `src/fold.c` so they show the same border box when opened.
- **2026-11-15:** Command 0.59.10 (patch): Change `<aside class="first-time">` toggle label to `"You may want to know..."`, omit the duplicate heading line above the toggle in interactive mode, and surround open `<aside class="first-time">` blocks with an ASCII box border (`[-] You may want to know... (<- to hide) ---...+`, ` | ... |`, ` +---...+`) sized to the longest wrapped line in `src/fold.c` and `src/render.c`.
- **2026-11-15:** Command 0.59.9 (patch): Anchor the attention line and viewport on the focused lens line inside `set_lens` (`src/pager_nav.c`) for all lens changes (`0–3` as well as cycling), and compute `max_top` after key dispatch in `handle_key_inner` (`src/pager_input.c`) so `st->top` is not clamped to the pre-reload document height.
- **2026-11-15:** Command 0.59.8 (patch): Simplify line Lb to `Showing <level> text` (with `<level> text` in the lens color) and in-page section lens lines to `Showing <level> text` / `Hiding <level> text` in `src/depth.c`; replace `hiding_line_here` with `lens_line_here` and add `cycle_lens` in `src/pager_nav.c` and `src/pager_input.c` so go back (`Left Arrow`, `a`, `;`) decrements 0–3 (wrapping 0 to 3) and activate (`Right Arrow`, `f`, `j`, `Return`) increments 0–3 (wrapping 3 to 0) while keeping the attention line on the focused lens line.
- **2026-11-15:** Command 0.59.7 (patch): Highlight the breadcrumb row (`emit_location_line` in `src/pager_draw.c`) across its full width with the attention-line style when `breadcrumb_focused(st)` is true (with `height > 2` and `location.nspans > 0`), and suppress the attention highlight on content rows while the breadcrumb row is focused.
- **2026-11-15:** Command 0.59.6 (patch): Replace `[N Level]` section heading prefixes and `Hiding <level> text (0N show)` hidden markers in `src/depth.c` with right-aligned `<p class="level-line">` notices (`23 hide novice text` / `01 show novice text`, with `<level> text` in the lens color); keep `B_META` tight above any `B_HEAD` in `src/render.c`; update `hiding_line_here` in `src/pager_nav.c` for `01 show`/`02 show`/`03 show`.
- **2026-11-15:** Command 0.59.5 (patch): Reorder the bottom status row in `src/pager_draw.c` to place keybindings first (`asdf jkl; Navigate  [] Select links  h Help  q Quit`, narrow fallback `h Help  q Quit`) followed by ` | ` and the lens (`0123 showing ...`), with the version right-aligned.
- **2026-11-15:** Command 0.59.4 (patch): Keep unspaced inline clusters (such as `"<i>synonyms</i>",`) together across line wraps in `layout_flow` and `wrap_cell` in `src/render.c`.
- **2026-11-15:** Command 0.59.3 (patch): Fix `layout_flow` and `wrap_cell` in `src/render.c` to insert word-separator spaces only when `had_space` is set, preventing extra spaces around inline tags such as `"<i>synonyms</i>"`.
- **2026-11-14:** Command 0.59.2 (patch): Update `tam:catalog` wording in `src/views.c` (`Guide > Catalog`, `All Pages A to Z`, `Page` / `Subject Matter` table headers) and remove the intro paragraph.
- **2026-11-14:** Command 0.59.1 (patch): Update `tam:topics` wording in `src/views.c` (`Browse topics`, `Topics Covered in Your Tamlinux User Guide`), remove the "Choose a subject" intro line, and sort topics alphabetically by title.
- **2026-11-14:** Command 0.59.0 (minor): Support `align="left"`, `align="center"`, and `align="right"` on `<p>` elements in `src/render.c`.
- **2026-11-14:** Command 0.58.0 (minor): Support `colspan` on `<th>` and `<td>` elements in `src/render.c`, spanning multi-column cells across the combined widths of spanned columns and their 2-space inter-column gaps in both tabular and stacked table layouts.
- **2026-11-14:** Command 0.57.0 (minor): subject browsing, unified search, page-kind lookup, and one generated learning-path catalog. Corpus 0.90.0 reorganizes canonical subject homes with a clean address break.


- **2026-11-13:** Corpus 0.82.1 (patch): Close the hub-to-step gap left by
  0.82.0. Twelve path hubs (`work-with-ai-locally`, `settle-in`,
  `first-steps`, `diagnose-from-principles`, `display-and-gpu`,
  `keep-it-healthy`, `make-it-yours`, `rescue`, `build-and-contribute`,
  `how-software-runs`, `understand-design`, `command-line-fluency`) now link
  every step in their `index.paths.tsv` record as a levelled stage link.
  Missing steps join an existing stage when it has room, otherwise a new
  stage with its own checkpoint is added; `understand-design` and
  `command-line-fluency` are restructured to five and six stages. No
  `<meta name="paths">` record changed. The independent audit of 0.82
  remains the next stage and needs the developer's word; learner review and
  packaged acceptance remain pending.
- **2026-11-13:** Corpus 0.82.0 (minor): Enforce the Paths contract from
  `docs/corpus-pedagogy.md` in the corpus build. `validate_path_pages` checks
  every `kind=path` page for three to six numbered stages, one to four
  existing page steps at an explicit `?level=0-3` lens, a checkpoint quiz per
  stage, exactly one capstone with a folded solution, and a Next paths list;
  `validate_global_entries` rejects path steps that are not contiguous from
  1. Rewrite the six thin topic paths (`desktop-basics`, `everyday-desktop`,
  `files-and-apps`, `people-and-security`, `terminal-stack`, `c11-systems`)
  to the path template, and normalize `first-steps`,
  `diagnose-from-principles`, `rescue`, `make-it-yours`,
  `session-and-desktop` and `settle-in` without changing their
  `<meta name="paths">` records. Reconcile the 0.81.0 plan records: mark
  absolute-beginner coverage Completed and correct the roadmap claim that the
  six new topic paths kept capstones. The independent audit of 0.82.0 is the
  next stage and needs the developer's word; learner review and packaged
  acceptance remain pending.
- **2026-11-12:** Command 0.55.0 (minor) & Corpus 0.81.0 (minor): Replace static `<nav class="learning-path">` blocks and `paths.json` with a dynamic `<meta name="paths" content="<id>:<step>, ...">` index (`index.paths.tsv`, `SCHEMA=2`) and sticky pager path tracking (`tam:paths`, `tam:path?id=`, `Switch course`, `Follow a path from here`, `Resume path`); retire standalone `beginner`/`intermediate`/`expert` hubs after migrating quizzes and capstones to topic paths; author the 17 remaining beginner backlog pages plus `use/tools/tam-journal.html` and `use/tools/tam-file-select.html` (`tamlinux-tools`); close all skill/anatomy gaps; enforce `report-component-coverage.py --check` (covering `tamlinux` and `tamlinux-tools`) inside `corpus-check`.
- **2026-11-14:** Command 0.56.0 (minor): Update `move_line_down` and `move_line_up` in `src/pager_links.c` to step through multiple links on the current attention line (and forward through breadcrumb links) before moving to the next or previous line.
- **2026-11-14:** Command 0.55.2 (patch): Underline interior spaces in unselected links in `src/pager_draw.c` while keeping leading and trailing boundary spaces unstyled.
- **2026-11-14:** Command 0.55.1 (patch) & Corpus 0.84.0 (minor): Remove retired `beginner`/`intermediate` level aliases from `src/`, `completions/`, `tools/`, `docs/`, `tests/`, `skills.json`, and `<meta name="skills">`; update `skills.json` with missing `.expert` cells and the `cryptography` domain; document the junior-high-to-world-expert path pedagogy contract in `docs/corpus-pedagogy.md` and `docs/corpus-authoring.md`.
- **2026-11-11:** Implement the approved [incremental corpus build](incremental-corpus-build.md):
  separate fast editing commands and independent C/corpus builds, content-hashed
  on-demand cache, uncached full verification, and precise compiler dependencies.
  Tooling only; no component version change. Timings and the existing journal
  coverage exception are recorded in the plan and implementation record.


- **2026-11-12:** Command 0.54.2 (patch): Make ] work like Tab (select next link anywhere on page) and [ work like Shift+Tab (select previous link anywhere on page). Update status line key hints to "[] Select links" and restore documentation in man page, help page, and first steps guide.
- **2026-11-11:** Command 0.54.1 (patch): Enable ANSI colors on 8-color Linux virtual consoles (TERM=linux). Fixes terminal capability initialization in terminal.c and unselected link color check in pager_draw.c; promotes unselected links to bold bright blue when underline is suppressed by ncv; retains reverse video for attention line and footer status rows.
- **2026-11-11:** Command 0.54.0 (minor): Rebind home-row keys to arrow synonyms (left hand a s d f for Left, Up, Down, Right; right hand j k l ; for Right, Down, Up, Left). Attention column moves to [ (left) and ] (right). g and backtick jump to the Guide index page.
- **2026-11-11:** Command 0.53.0 adds the libtam 0.6.0 startup barrier during a system bundle apply. The approved bundle integration follows the [public delivery plan](https://github.com/greenermoose/tamlinux-tools/blob/dev/docs/plans/tam-bundle.md).

- **2026-11-10:** Command 0.52.1 (patch): Hiding sections of welcome page by level
- **2026-11-10:** Command 0.52.0 (minor): links activate only when the
  attention line is on them; moving the attention line off a link deactivates it.
  Right Arrow follows an active link immediately, shows all text if on a
  hiding line, navigates forward through history if not at the forward tip,
  or prompts to move to the next link on the page ("No forward history. Move
  to next link? (-> again)"). A second Right Arrow jumps the attention line
  to the next link below and activates it. If no more links exist on the page,
  Right Arrow prompts to open the next page in the learning sequence if `<meta name="next">`
  is set ("No more links. Open <name>? (-> again)"), and a further Right Arrow
  opens it. If neither a link nor next page exists, displays "No more links and no next page".
- **2026-11-10:** Command 0.51.1 (patch): line Lb now names the lens digit
  first and drops the colon: `0 Showing all text`, `1 Showing novice text`,
  `2 Showing learner text`, `3 Showing expert text`. The digit and the level
  name both carry the level color; the words `Showing` and `text` stay
  dimmed, as before.
- **2026-11-09:** Command 0.51.0 (minor): implement the approved bundle design's version and ownership readers. Only a command inside a bundle reads its BUNDLE identity; a dormant bundle does not change older or development commands. `tam where PATH` asks tam-bundle first and the native package manager otherwise.

- **2026-11-09:** Command 0.50.4 (patch): the host-profile check in
  `src/install.c` recognizes Arch through `ID=arch` or an `ID_LIKE`
  containing `arch`, and no longer through the `omarchy` ID. The packaging
  repository applied this change as a patch; with it in the source, the new
  bundle recipes build tam unpatched. The developer chose changing tam over
  adding patch support to recipes.
- **2026-11-08:** Command 0.50.3 (patch): on a terminal without an
  alternate screen, such as the Linux console, quitting the pager keeps the
  last page visible, scrolls it up one line and leaves the cursor at the
  start of an empty bottom line, so the shell prompt has clear space. The
  developer chose this over clearing the screen.
- **2026-11-07:** Corpus 0.76.0 (minor): new Maintaining pages for
  `tam-boot` (startup time split into machine work and waiting for you) and
  `tam-meter` (power, temperature and wakeup readings), so every product
  command has a corpus mention again.
- **2026-11-07:** Command 0.50.2 (patch): the two-row footer keeps the
  selected link's destination visible (a long label is shortened with "..."),
  drops the title before the line and range on a narrow row, and keeps an
  external link's confirmation prompt; the pager tests read the new footer
  rows. Corpus 0.75.4 regroups the links on the Guide index page.
- **2026-11-07:** Command 0.50.1 (patch): pager footer lines use the same
  attention-line color as the focused status row.

- **2026-11-06:** Command 0.49.1 (patch): every manual section/subsection is
  a complete alphabetical document for scrolling and in-page search. Section
  capture grows with the installed apropos index under the existing deadline;
  duplicate page/section entries are collapsed. Keyword results retain paging.

- **2026-11-01:** `tam whatis <term>` synonym for `tam explain <term>`; in-pager `w` key opens `whatis:` prompt for glossary term lookup with closest-match resolution across exact, prefix, word, and fuzzy distance.
- **2026-10-31:** Command 0.48.0 (minor): Line b difficulty level display and highlighting: shows `Showing 0: all text`, `Showing 1: beginner level text`, `Showing 2: intermediate level text`, or `Showing 3: expert level text` on line b for the selected difficulty level; highlights level tokens in cyan, green, yellow, and magenta with bold monochrome fallback; preserves related links on line c.
- **2026-10-31:** Command 0.47.0 (minor): Pager page scrolling: Space and PgDn scroll down so the last line showing becomes the first line, or show the last full page; Shift-Space, PgUp, and b scroll up so the first line showing becomes the last line, or show the first full page; attention row lands on the first visible line or moves to bottom/top when at document boundaries.
- **2026-10-30:** Command 0.46.0 (minor): Replaced pager_draw.c help overlay with regular HTML page help/index.html; help keys (h, ?) display help and return to invoking page; regular navigation and display.
- **2026-10-30:** Command 0.45.2 (patch): Wordsmithing help screen and other pages
- **2026-10-30:** Command 0.45.1 (patch): emit terminfo `sitm` (CSI 3m) for italic spans when the terminal description provides it.

- **2026-10-29:** Command 0.45.0 (minor): add `-v` as an alias for `--version`, retaining `-V`.

- **2026-10-28:** Command 0.44.1 (patch): Wordsmithing welcome and first steps pages
- **2026-10-27:** Corpus 0.44.0 (minor): twelve foundational glossary pages, a Guide index link and contextual explanations for first steps, shell and filesystem (`0fcddfe`, index `d1beac0`). Corpus checks passed; learner and packaged review remain pending.

- **2026-10-25:** Corpus 0.43.8 (patch): TCK25 Improving track completion and enforcement.
  Migrated `knowledge/tam.html` to full ladder anatomy with captured read-only examples,
  mapped `contributing` skills, and folded quizzes; enabled track-wide build enforcement
  for Improving in `knowledge/learn/skills/skills.json` (`enforce_tracks: ["use", "maintain", "improve"]`).
  Whole-corpus anatomy warnings dropped from 6 to 4; unclassified pages fell from 37 to 36;
  unmapped pages fell from 77 to 76. The Improving track has zero anatomy warnings and zero gaps.
  Next TCK25 work: migration of Learning or Installing lessons.

- **2026-10-25:** Corpus 0.43.7 (patch): TCK25 Improving track migration (slice 5).
  Migrated `ecosystem/package-versions.html` and `ecosystem/virtualization.html` to full ladder
  anatomy with captured read-only examples, mapped skills, and folded quizzes;
  mapped `software` and `contributing` skills. Anatomy warnings dropped from 8 to 6; unclassified
  pages fell from 39 to 37; unmapped pages fell from 79 to 77. Next TCK25 work:
  remaining Improving lesson (tam.html), then track-wide build enforcement.

- **2026-10-25:** Corpus 0.43.6 (patch): TCK25 Improving track migration (slice 4).
  Migrated `improve/ai-performance.html` and `ecosystem/patches.html` to full ladder
  anatomy with captured read-only examples, mapped skills, and folded quizzes;
  mapped `hardware` and `customizing` skills; alphabetized terms in the Glossary
  hub (`learn/glossary/index.html`). Anatomy warnings dropped from 10 to 8; unclassified
  pages fell from 41 to 39; unmapped pages fell from 83 to 79. Next TCK25 work:
  remaining Improving lessons (package-versions, virtualization, tam.html), then
  track-wide build enforcement.

- **2026-10-25:** Corpus 0.43.5 (patch): TCK25 Improving track migration (slice 3).
  Migrated `improve/zram.html` and `improve/toolchains.html` to full ladder
  anatomy with captured read-only examples, mapped skills, and folded quizzes;
  resolved all page gaps for `contributing` domain skills (`contributing.beginner`,
  `contributing.intermediate`, `contributing.expert`) and expanded `hardware`
  skills coverage. Anatomy warnings dropped from 14 to 10. Next TCK25 work:
  remaining Improving lessons (ai-performance, patches, package-versions,
  virtualization, tam.html), then track-wide build enforcement.

- **2026-10-25:** Corpus 0.43.4 (patch): TCK25 Improving track migration (slice 2).
  Migrated `improve/terminal.html` and `improve/efficiency.html` to full ladder
  anatomy with captured read-only examples, mapped skills, and folded quizzes;
  resolved page gap for `desktop.expert` and expanded `hardware` and `customizing`
  skills coverage. Anatomy warnings dropped from 18 to 14. Next TCK25 work:
  remaining Improving lessons (zram, toolchains, ai-performance, patches, package-versions,
  virtualization, tam.html), then track-wide build enforcement.

- **2026-10-25:** Corpus 0.43.3 (patch): TCK25 Improving track migration (first
  slice). Migrated `improve/scripting.html` and `ecosystem/lua.html` to full ladder
  anatomy with captured read-only examples, mapped skills, and folded quizzes;
  classified `improve/index.html` hub; resolved gaps for `customizing.beginner`,
  `customizing.intermediate`, and `customizing.expert`. Anatomy warnings dropped
  from 22 to 18. Next TCK25 work: remaining Improving lessons, then track-wide
  enforcement.

- **2026-10-27:** Command 0.44.0 (minor): external HTTP(S) links hand off to an optional browser with pager confirmation and OSC 8 support; Fred reports external links work, with acceptance details still unrecorded. See the [plan](external-links.md).
- **2026-10-25:** Corpus 0.43.2 (patch): TCK25 Maintaining completion and
  enforcement. Migrated `hardware/resources.html` and `ecosystem/packaging.html`
  to full ladder anatomy with captured read-only examples, mapped skills, and
  folded quizzes; classified `maintain/index.html` hub; enabled track-wide
  anatomy and quiz enforcement for Maintaining (`enforce_tracks: ["use", "maintain"]`).
  Maintaining has zero anatomy warnings. Next TCK25 work: migration of Learning,
  Installing, or Improving.

- **2026-10-23:** Command 0.43.2 (patch): the developer's "See also ->"
  relatives leader. On a page that lacks the reader's active learning level,
  line c's leader changes for all lenses from `<Level> text:` to
  `See also -> `, so the arrow clarifies that the listed items are followable
  links to related pages offering that level rather than introducing the text
  below.

- **2026-10-22:** Corpus 0.42.3 (patch): the developer said "Proceed" to
  the proposed logs/power TCK25 slice. Migrated both existing lessons, corrected
  unsupported diagnostic/power guarantees and added no command behavior or new
  pages. The next Maintaining slice is resources, packaging and the hub;
  part-wide enforcement and learner/packaged acceptance remain pending.

- **2026-10-22:** Command 0.43.1 (patch) and corpus 0.42.2 (patch): the
  developer's arrow-key hints. Answers read `[+] <label> (-> to show)` and
  `[-] <label> (<- to hide)`, because the arrows are the most convenient
  keys where they exist; `+`, `-`, Enter, `r` and `*` keep working. Right
  Arrow now toggles the answer on the attention line even when its link is
  not selected (a selected ordinary link is still followed), so the hint
  always works; it stays a toggle, as decided for 0.42.0.
- **2026-10-22:** Command 0.43.0 (minor): the developer's Left Arrow rule.
  On a shown answer whose `[-]` link is selected or on the attention line,
  Left Arrow hides it; on a hidden answer, or anywhere else, it goes back
  in reader history, and on the first page it reports "no earlier page" as
  before. `+`, `-` and Left Arrow share one lookup of the answer "here".
- **2026-10-22:** Command 0.42.0 (minor) and corpus 0.42.1 (patch): the
  developer's answer keys. A hidden answer reads `[+] <label> (Press + to
  show)` and a shown one `[-] <label> (Press - to hide)`. `+` shows and `-`
  hides the answer whose link is selected or on the attention line; on any
  other line they report "Move to a [+] line to show an answer" or the `-`
  equivalent, and a key that matches the current state does nothing. Enter
  and Right Arrow keep toggling as silent synonyms. `r` and `*` are
  unchanged. The help overlay and `tam(1)` list the keys; the Learning paths
  page (`learn/paths/index.html`) now tells readers to press `+`.
- **2026-10-22:** Command 0.41.0 (minor): refactoring step 7, the man page
  cache the developer asked for with the rule "use disk space to free up CPU
  cycles and RAM" (private D188). groff's HTML is stored in
  `$XDG_CACHE_HOME/tamlinux/tam/man/<FNV-1a hash of the real source
  path>.html` (directory 0700, files 0600, atomic writes) after a stamp line
  `<!-- tam-man-cache 1 SIZE MTIME PATH -->`. A stamp mismatch re-renders
  into the same file, so a source never leaves a stale second entry; a
  removed source leaves one orphan, and deleting the directory is always
  safe. `tam`'s own processing after groff (cross-reference links) still
  runs every time. `man bash`: 1,118 ms cold, 55 ms cached; `git` 210 to
  35 ms. The cultivar-identity and UTF-8 helpers stay in `tam` until a
  second command needs them. Test scripts now set `XDG_CACHE_HOME` and
  `XDG_RUNTIME_DIR` inside their temporary directory.
- **2026-10-22:** Command 0.40.5 (patch): refactoring step 6 (private D188),
  a move with no behaviour change. Source layout: `tam.c` command line and
  subcommands; `identity.c` cultivar and corpus version; `corpus.c` corpus
  discovery, page resolution, page reading and related pages; `views.c`
  topic guide, keyword index and topics; `pager.c` run loop and globals;
  `pager_draw.c` screen, level and status rows; `pager_input.c` key and
  terminal-reply reading; `pager_links.c` link selection, breadcrumb focus
  and line movement; `pager_nav.c` following, history, anchors, folds and
  the lens; `pager_search.c` search and prompts. Function bodies moved
  unchanged by a script that cut at top-level function boundaries; only the
  5 command and 34 pager functions another module calls are exported, from
  the private headers `corpus.h` and `pager_int.h`; everything else stays
  `static`. Output matches 0.40.4 byte for byte and every PTY test passes.
- **2026-10-22:** Command 0.40.4 (patch): refactoring step 5 (private D188).
  `src/html_scan.c` is the one tag scanner: `tam_tag_read()` (quote-aware,
  comments as a unit, lower-case names in which a hyphen continues the name,
  a `complete` flag), `tam_tag_is()` and `tam_html_attr()`/`tam_tag_attr()`,
  which parse attributes as name=value pairs. The renderer's parse loop,
  attribute reader and breadcrumb extraction, `depth.c`'s helpers and
  `fold.c`'s scanner all use it; each caller keeps its own handling of an
  unterminated tag (the renderer shows a lone `<` as text). Fixed: an
  attribute named inside another value (`title="href=x"`) or with a longer
  name (`data-href`) was read as `href`, and `<abbr>` in a breadcrumb
  matched `<a`. Line count is about unchanged; four sets of tag rules
  become one. All 108 guide pages at four levels, 25 fixture and golden
  pages, 36 generated pages, 25 man pages and 83 Info manuals are
  byte-identical to 0.40.3.
- **2026-10-22:** Command 0.40.3 (patch): refactoring step 4 (private D188).
  `src/address.c` owns addresses: `tam_addr_kind()` (guide, man, Info, tldr,
  view, action, external, fragment, standard input), `tam_addr_takes_lens()`,
  `tam_addr_param()` (percent-decoded query values) and `tam_address_load()`,
  one route table for every scheme. `tam show`, the pager and `tam man`,
  `tam tldr` and `tam info` all use it; their three private loaders and
  `tam show`'s five scheme branches are gone, and `src/views.h` declares the
  corpus views and `tam_corpus_page_document()`. Fixed by sharing: guide
  links opened from the man, tldr and info commands were read raw (no
  levels, folds or level line) and joined without the corpus path check;
  `man:` (the man breadcrumb's link) failed under `tam show`; `--level`
  reached only `tam:topics`. Unknown schemes are treated as external links.
  Every generated page compared is byte-identical to 0.40.2.
- **2026-10-22:** Command 0.40.2 (patch): refactoring step 3 (private D188).
  `src/html.c` owns HTML escaping (`tam_html_escape`, `tam_html_cat`,
  escaping `& < > " '`) and the page builder (`tam_page_begin` with title,
  optional head links and breadcrumbs; `tam_page_end`; `tam_page_render`),
  used by every generated page; the six private escapers and hand-written
  framings are gone. libtam's `tam_path_join`, `tam_path_join_under`,
  `tam_xdg_path` and `tam_str_cat_json` replace `join_path`, `safe_join`,
  `tam_state_path`/`ensure_dir_exists` and `ask.c`'s JSON escaper. Corpus
  page paths still refuse URLs; `..` is now refused as a path component
  rather than anywhere in the name. A new state directory is created 0700.
  `install.c` keeps its bounded `json_escape_into`, which fits fixed-size
  evidence fields without splitting an escape. The Info navigation bar and
  the topics view now escape names and summaries; every page compared
  (36 generated pages and commands, 83 Info manuals) is byte-identical to
  0.40.1.
- **2026-10-22:** Command 0.40.1 (patch): step 2 of the developer-approved
  refactoring sequence (private D188). `man.c` runs `man -w`, `apropos` and
  groff through libtam 0.4.0's `tam_exec`, with `env LC_ALL=C PAGER=cat
  MANPAGER=cat` in the argv instead of the private fork runner, and no shell.
  gzip man pages are read with zlib (`tam_read_gzip_file`, shared with Info);
  bzip2, xz and zstd go through their decompressor as argv. groff gets
  `TMPDIR` and its image directory set to a fresh directory under
  `$XDG_RUNTIME_DIR/tamlinux/tam/` (else the cache directory, else `/tmp`),
  removed after each render. Output for every man, tldr and apropos page
  checked is byte-identical to 0.40.0. The build links libtam statically,
  drops the RUNPATH and requires libtam 0.4.0; `source-build.json` pins
  libtam `a051ebf` (0.4.0) for source upgrades, keeping `dbus-1` because
  building libtam still compiles its portal library.
- **2026-10-22:** Command 0.40.0 (minor): the developer's status row,
  `<Page Title> | L<line> <range>/<total> | <Level> text 0123 | h Help  Esc
  Quit  [] Select links  -> <link>`, with `v<command> (<corpus>)` right
  aligned "so I'll know which version I'm testing". The `< Back`, `` `
  Guide ``, `q Quit`, `u Up` and key-list hints are removed as confusing; the
  help overlay keeps every key, and `q` still quits. Messages take the link's
  place while they show. Narrow rows drop the title first (the breadcrumb
  repeats it), then the link, then the key hints; the line, range, lens and
  version stay.
- **2026-10-22:** Command 0.39.2 (patch): the top of a page is its title,
  `L1`. The developer: the level line "is not part of page content; it is a
  page display control line." `x`, `.`, Home, an empty `#` link and `` ` ``
  on the Guide index scroll to the top, keeping the level lines in view, and
  put the attention line on the title. Up still reaches `Lb` and `La`.
- **2026-10-22:** Command 0.39.1 (patch, the version the developer named):
  status-row line labels and lens selector. A page opens on its title, `L1`;
  the leading level lines are `Lb`, `Lc`, ... and the focused breadcrumb row
  is `La`. The visible range and total count only numbered lines, so the
  Welcome page reads `L1 1-31/48` where 0.39.0 read `L2 1-32/49`. The lens
  reads `All text 0123` (100 columns or wider), `All 0123` (60 to 99) or
  `0123`, with the lens digit underlined, or bracketed as `[0]123` where
  the terminal cannot underline; `(not on page)` still follows a missing
  lens level.
- **2026-10-21:** Command 0.39.0 (minor): the developer's pager layout. A
  dimmed, right-aligned level line sits between the breadcrumb and the page
  heading, `<Level> text [on <Level> path] [(no <Level> text)]`, with the
  path linked; it replaces the level bar and the "Written for" banner. A page
  without the lens level adds a second right-aligned line,
  `<Level> text: A | B | C`, linking up to three relatives at that level,
  separated by bars because titles hold commas, and never the level path,
  which the line above already links. A line too long for the width wraps
  left-aligned. Keys `0`-`3` and the help overlay remain the way to switch
  levels; no clickable level chooser replaces the bar's links. Rendered by a
  `<p class="level-line">` block and a new dim style (terminfo `dim`, skipped
  on the attention line).
- **2026-10-21:** Command 0.38.1 (patch): preserve the pager cursor's blank/text
  kind when resize reflow finds equal logical offsets. PTY screen tests cover
  text and blank anchors across width changes. The packaged Foot/Linux-console
  review remains pending; no development installation or package promotion is
  implied.
- **2026-10-21:** On the developer's explicit boot/Snapper/Rescue continuation,
  migrated three Maintaining ladders and added Rescue (corpus 0.42.0).
  Practice remains read-only or scratch; no actual boot or snapshot mutation
  is needed for completion. Remaining Maintaining pages and enforcement,
  learner review and packaged acceptance stay open.
- **2026-10-21:** Corpus 0.41.0 (minor): TCK25 Maintaining recovery slice,
  on the developer's continuation request. Migrate rollback and emergency
  recovery, add three glossary terms and connect Intermediate planning from
  Keep it healthy. Use captured scratch/read-only tasks instead of assumed
  disk repairs, arbitrary generation activation or emergency reboots.
  Command remains 0.38.0; remaining Maintaining migration, learner review
  and package acceptance stay open.

- **2026-10-21:** Corpus 0.40.0 (minor): TCK25 Using migration and new
  Command-line fluency path. Add validated per-part anatomy enforcement,
  preserve warning-only behavior elsewhere, and allow a path to map visited
  skill levels beyond its starting level. Convert the three level paths to
  the agreed format. Command remains 0.38.0; no live GUI, learner or packaged
  acceptance is inferred from source checks.

- **2026-10-21:** Corpus 0.39.0 (minor): TCK24 scaffolding, on the developer's
  "Continue" after the pilot-review status report. Optional learning metadata
  supports gradual migration: unknown supplied values/IDs and dangling teaching
  references are errors; anatomy gaps warn. JSON and new sidecars preserve the
  ten-column index.tsv. Coverage separates pages, paths and gaps; no learner
  score or stored progress. Command remains 0.38.0; review is not claimed.

- **2026-10-21:** Corpus 0.38.0 (minor): TCK23 pilot source. Rewrite pipelines,
  permissions and updates to the teaching contract; add two goal paths and
  their hub, linked from Welcome and Learning. Fixed-input exercises replace
  uncaptured output; maintenance tasks inspect ownership and prepare recovery
  without changing packages. Developer pilot review is pending before TCK24.
  Command remains 0.38.0; no deployment or acceptance is implied.

- **2026-10-21:** Command 0.38.0 (minor): TCK22, with corpus 0.37.1
  (patch), implements the approved folding, quizzes and block-level levels contract.
  Number folds before filtering so a level change never reveals another
  question's answer; keep the open set in the pager and pass it privately to
  the loader. Pipe output collects answers at section ends. Generated level
  labels replace manual heading prefixes on 23 pages. See the
  [implementation record](../../work/history/2026-10-21-tam-folding.md).

Entries are dated historical decisions; the current sections and roadmap above
resolve superseded schedules. Do not execute a former plan from this history.

- **2026-10-21:** Command 0.37.1 (patch): the "Written for" banner picks
  related pages from the index's parent links: children, then siblings, then
  the parent, each offering the lens level and ranked by shared
  prerequisites, then title, at most three. A page with no such relative
  links only the level path. The developer accepted this over the TCK21
  rule (same track, shared prerequisites, title), which gave poor picks.
- **2026-10-21:** Command 0.37.0 (minor) delivers TCK21, the sticky level
  lens. Keys `0`-`3` set the reader's lens and re-render the page in place
  without a history entry; the lens holds across links, Back and Forward
  and is saved in `$XDG_STATE_HOME/tamlinux/tam/level` only when the reader
  changes it. `TAM_LEVEL` overrides the file and is never written back;
  `--level` and an address with `level=` override both for one run, and a
  followed link with `level=` sets the lens. History and links keep
  addresses without `level=`; `=` shows the address with the lens. Guide
  pages and the generated topic views (`tam:explain`, `tam:topics`,
  `tam:keywords`) take the lens; man, Info, tldr, other `tam:` pages and
  standard input report that they have one level. Piped output shows only
  the level the command or address names, never the saved lens, so scripts
  stay reproducible. A level bar replaces the "Depth:" line, a one-line
  marker stands where a section is hidden, the status row shows the lens
  (with `(not on page)` where it applies), and a page or topic without the
  lens level is shown whole under a "Written for" banner linking up to
  three same-track pages at that level (ranked by shared prerequisites,
  then title) or the level path, so `tam show --level` and
  `tam explain --level` no longer fail there. `welcome_seen` moves to
  `tamlinux/tam/`; "Depth" is gone from reader-visible text.
- **2026-10-21:** The developer approved the learning levels plan (Tamlinux
  decision D184, amending D174). Keep three levels, with keys and numeric
  addresses 1-3 unchanged; novices get an on-ramp (the First steps goal
  path, folded "New to this?" asides, glossary links) instead of a fourth
  level. "Level" is the reader's 0-3 lens and "path" is a reading order;
  "Depth" is retired from reader-visible text. The lens is sticky across
  pages and sessions (default All), explicit `?level=` links set it, and
  filtering shows one level plus untagged content. Every page opens at
  every lens, with a banner where its level differs. Self-quizzes fold in
  the pager (Enter, `r`, `*`) and print collected answers in pipe output.
  Paths come in two families: level paths and goal paths. TCK20 (the
  contract) shipped with the plan; no component version changed.
- **2026-10-21:** `tam` keeps all its state in `$XDG_STATE_HOME/tamlinux/tam/`
  (fallback `~/.local/state/tamlinux/tam/`), Tamlinux decision D185. The
  level lens will be `tamlinux/tam/level`. TCK21 moves `welcome_seen` there
  from the top level of `tamlinux/`, with no migration because nothing reads
  it. This keeps `tam` in the `tamlinux` namespace it uses for its corpus
  and version file, with the subdirectory saying which component owns
  the files.

- **2026-10-20:** Command 0.36.0 (minor) opens `tam search` results in the
  pager. On a terminal the command shows the existing Guide Search page at
  `tam:search?query=<terms>`, whose result links are followable and whose
  `Search again` link reopens the guide search prompt. `--pipe` (formerly a
  no-op) and output that is not a terminal keep the plain-text listing;
  `--json` is unchanged; a search with no match still prints the miss
  suggestions to standard error and exits 1 without opening the pager.
- **2026-10-20:** Command 0.35.0 (minor) reports the operating system and
  Tamlinux separately (Tamlinux decision D181). `tam inspect` shows the
  distribution as `Operating system: Arch Linux (rolling)`, prints
  `OS version` only when os-release has `VERSION_ID`, and shows
  `Tamlinux cultivar: <Name> <version>` from the invoking user's
  `~/.config/tamlinux/version` and `cultivar` files (the `PKEXEC_UID` user
  under `pkexec`). `tam --version` prints the same cultivar line. Two findings
  join the Check Contract: `os_identity` (warns when `/etc/os-release` names a
  different distribution from `/usr/lib/os-release`) and `tamlinux_version`
  (info when the user has no deployment). The version file still wins over
  `$TAMLINUX_VERSION`. Corpus 0.36.1 (patch) documents the rows and updates
  the product-version description.
- **2026-10-20:** `make install` refuses a dirty checkout. An agent committed
  page edits, skipped the follow-up index commit and installed, so the
  development install reported corpus `ae1fa41-dirty`. The committed index
  records each page's commit history and is always one commit behind after a
  page commit; prose in `AGENTS.md` was the only safeguard. The new
  `check-clean-tree` target runs after the index rebuild and stops an install
  when any command or corpus path is uncommitted, naming the index follow-up
  commit when that is the only change. Staged (`DESTDIR`) installs and sources
  without their own `.git`, such as the Nix package, are not checked. Tooling
  and tests only; no component version change.
- **2026-10-20:** Command 0.34.0 (minor) adds pager link keys `]` and `[` with
  Tab and Shift-Tab kept as aliases, and restricts `N` to previous search hit
  when a search query is active (TCK15, [plan](pager-quick-keys.md)).

- **2026-10-20:** The developer approved the [pager quick keys plan](pager-quick-keys.md)
  (Tamlinux decision D176) and asked for it to be written for another agent to
  build. `]`/`[` select links, with Tab/Shift-Tab kept as aliases; `N` means
  only the previous search hit; `=` shows a `page:`, `man:`, `info:`, `tldr:` or
  `tam:` address that `tam show` reopens; `\` searches the Guide with labelled
  prompts; the status row reads `L65 3-78/79`; the Guide index gains a Quick
  keys table with `tam:help` and `tam:prompt:page-search` links and keeps tldr
  pages. He rejected Tab and Shift-Tab as jumps to `tam:topics` and `tam:tldr`.
  TCK15–TCK19; no version change until TCK15.
- **2026-10-20:** Command tests no longer depend on what the pages say
  ([developer loop](dev-loop.md), TCK13, TCK14). A correct reordering of the
  index links failed a pager test that asserted the live link order. Interactive
  tests in `tests/run.sh` now read `tests/fixtures/`, `make check-repo` rejects
  an unmarked live-corpus interactive test, and `make dev` names the failing
  check and says whether the pages or a test need fixing. Tooling and tests
  only; no component version change.
- **2026-10-20:** The developer approved the [developer loop](dev-loop.md)
  (TCK11, TCK12). `make dev` becomes his own path from saved edits to a
  committed, tested development install: it commits every changed path except
  other sessions' claimed paths, proposes the version bump for each changed
  lane, makes the separate index commit, installs to `~/.local/dev` and asks
  before pushing `dev`. Plain `make`, `make all` and `make install` stay
  non-interactive for packaging and agents. A drift checker in `make test`
  compares copied facts with their sources, and `docs/repo-map.md` says what
  each top-level entry is. Tooling only; no component version change.
- **2026-10-20:** Command 0.32.0 (minor) puts the pager's letter keys on the
  home row, mirrored on each hand (D175, TCK10, [plan](pager-home-row-keys.md)).
  `d`/`k` and `s`/`l` move the attention line one row down and up, sharing the
  arrows' breadcrumb behavior. `a`/`j` and `f`/`;` move an attention column
  from link to link along the attention line, wrapping; the column is drawn as
  a band as wide as the caught link on every content row and clears when the
  line, selection or page changes, or on `g`/Enter. `g` follows the selected
  link and `h` toggles help. `x`/`.` and `c`/`,` go to the top and bottom; `G`
  is retired. This replaces 0.31.1's `a`/`f` reading-order and `s`/`d`
  link-jump meanings. Corpus 0.33.5 (patch) teaches the keys on the welcome
  page.
- **2026-10-20:** Command 0.31.5 (patch) makes in-page links work. The
  renderer records `id=` and `<a name=>` targets by block, and Enter or Right
  Arrow on a `#fragment` link puts its target on the first content row; Left
  Arrow returns. Man pages were the visible case: groff's contents list links
  to `<a name>` targets inside headings, and the old text search matched the
  link itself, so following it did nothing. Pages without anchors fall back to
  a heading, then unlinked text. Regression fixture:
  `tests/fixtures/pager-anchors.html`.
- **2026-10-19:** Command 0.31.4 (patch) fixes Down Arrow on the breadcrumb
  row. Down (and `j`) now returns to the attention line where it was, instead of
  jumping to the first page link. On a page whose only links are breadcrumbs,
  the old behavior left Up and Down unable to move the attention line. Up from
  the first line still focuses the last breadcrumb link (the developer kept
  0.31.1's behavior); `s`/`d` still move between breadcrumb and page links.
  Regression fixture: `tests/fixtures/breadcrumb-only.html`.
- **2026-10-19:** Command 0.31.3 (patch) shortens the default message so it
  shows in full in a half-height window: bare `tam` drops `tam search`,
  `--terse` and `--verbose` (still listed by `tam --verbose`), and usage
  lines read `tam <subcommand> [arguments] [--options]`. Corpus 0.33.1
  (patch) rewords the welcome page. Both changes are the developer's.

- **2026-10-19:** Command 0.31.2 (patch) fixes table layout: a table wider than
  the terminal keeps its columns and wraps the widest ones instead of stacking
  every row. Topic list headings change to Topics A to Z and Keyword Index.
  Corpus 0.32.4 (patch) corrects topic keywords; the developer chose the patch
  bump so changed keywords are not delivered under 0.32.3.

- **2026-10-18:** The developer accepted [source upgrades and stage switching](upgrade.md)
  for a subsequent implementation session: TCK6–TCK8, development-prefix source
  installs, independent code-based component versions and paired release tags.
  Approval is recorded in the [planning session](../../work/history/2026-10-18-tam-update-check-plan.md#approval-and-handoff).
  No implementation, installation or stage promotion occurred during planning.
- **2026-10-18:** The developer approved Installing, Learning, Using, Maintaining,
  Improving as the spine, Learning routes through shared pages, and arbitrary
  man lookup within the guide. Corpus target 0.31.0 and companion command target
  0.30.0 are owned by [one work plan](knowledge-system-0.31.0.md). The seven-part
  contents and three-track design are superseded. Parser/installer version
  reservations are withdrawn; those features remain deferred.
- **2026-10-18:** Adopted [plan maintenance](../plan-maintenance.md): explicit
  status/evidence/replacement, stable historical addresses, complete plan index,
  synchronized roadmap/current contract, and a handoff in the owning plan.
- **2026-10-18:** Reconciled the current corpus to 0.30.0 (`d13c1f6`, Snapper).
  No version bump, code change, deployment or visual acceptance in this planning
  session. Pager portability physical acceptance remains pending.
- **2026-10-18:** Command 0.31.1 fixes fixed-row breadcrumb navigation in the
  interactive pager. From the first document line, Up Arrow focuses the last
  breadcrumb link; Up Arrow moves among breadcrumb links and Down Arrow returns
  to page links. `a`/`f` move horizontally among breadcrumb links, `s`/`d`
  move vertically between breadcrumb and page links, and Tab/Shift-Tab include
  breadcrumb links in the normal sequence. Regression coverage uses the
  `tam man` landing page and verifies both breadcrumb destinations. Corpus
  remains 0.32.0.

- **2026-10-17:** Command 0.29.3. Only whitespace with non-space hyperlink
  text on both sides receives selected-link emphasis. This keeps the layout
  separator before a hyperlink outside the highlighted region.

- **2026-10-17:** Command 0.29.2. Whitespace characters inside the selected
  hyperlink now receive the same bold reverse-video style as its other
  characters. Unselected links keep the existing leading-space behavior.

- **2026-10-17:** Command 0.29.1. Selected hyperlinks now use bold reverse
  video, with underline fallback where reverse video is unavailable. Added a
  PTY assertion for the selected style and kept the command and corpus
  versions independent; the corpus remains 0.29.0.

- **2026-10-17:** Pager display portability implemented as command 0.29.0.
  The existing pager now uses terminfo capabilities, buffered row updates,
  Unicode display-cell geometry and retained-layout reflow. Its focus uses a
  charcoal color where supported and reverse video on the Linux console and
  monochrome terminals. Because this is a user-visible capability, the planned
  shell syntax dissection and installation framework milestones move to
  0.30.0 and 0.31.0. See
  [pager display portability](pager-display-portability.md).

- **2026-10-08:** Separate `tam` component repository prepared locally.
- **2026-10-08:** Fred specified: "Bare tam should print a concise intro and
  exit. tam browse should open the guide."
- **2026-10-08:** C with `libtam` replaces the earlier Python proposal.
- **2026-10-09:** Fred approved this plan and requested committing the prepared
  work. Command implementation remains the next milestone.
- **2026-10-09:** Command foundation implemented (milestone 1). `tam 0.0.1`
  builds with GNU Make and `cc` (GCC) against an installed `libtam 0.1.0`,
  dynamically linked with an rpath for the `/usr/local` development install.
  `tests/run.sh` checks bare/help/version behavior, no-state, cultivar-version
  resolution, control-sequence-free piped output and argument errors.
- **2026-10-09:** The Tamlinux version reported by `--version` is labelled
  **"Tamlinux cultivar"**. Fred: "In the future, we will give each version of
  Tamlinux as a whole a cultivar name as well as a version number. There is no
  cultivar name yet, so we just call it 'Tamlinux cultivar'." The intended
  future shape is `Tamlinux cultivar <name> <version>` (e.g. `Tamlinux cultivar
  blue sparkler 1.0.0`); the name source is not yet defined.
- **2026-10-09:** Offline guide implemented (milestone 2). Fred approved a
  **native renderer** rather than an external browser (so `tam` works before the
  desktop and on minimal systems), with text derived at runtime from the same
  HTML and committed snapshots as golden fixtures. Corpus pages `index`, `welcome`,
  `install/`, `shell/pipelines` and `man/` were authored; links are
  root-relative and resolved against the corpus root. Recorded in the
  [offline-guide plan](offline-guide.md). Command version bumped to `0.1.0`
  for the new `browse` capability (Fred: bump the minor number when adding a
  feature), and the versioning convention above was recorded.
- **2026-10-09:** Pager navigation keys added (Fred's request): `Esc` as well
  as `q` quits; the right arrow follows the selected link (like `Enter`) and
  the left arrow goes back (like `u`). Version bumped to `0.2.0` (new input
  capabilities).
- **2026-10-09:** `tam help` added as an exact alias of `tam --help` (Fred's
  request: "update tam so tam help works the same as tam --help"). Extra
  arguments remain a usage error. Version bumped to `0.3.0` (new user-visible
  invocation).
- **2026-10-09:** Orientation and curated explanation implemented (milestone 3).
  Fred approved a combined slice with orientation (`tam welcome`) and curated
  explanation (`tam explain <topic>`). `tam welcome` opens the orientation guide
  in the interactive pager (or plain text when piped) and atomically records an
  ISO 8601 UTC timestamp in `$XDG_STATE_HOME/tamlinux/welcome_seen` only after
  successful display. Strict isolation is verified: bare `tam`, `browse`,
  `help`, `version`, and `explain` never touch welcome state. `tam explain`
  resolves curated topics (`pipelines`, `redirection`, `man`, `welcome`, `install`),
  emits clear diagnostics on misses, and treats arbitrary shell metacharacters
  strictly as query data without executing them. Command version bumped to `0.4.0`.
- **2026-10-09:** Installation inspection implemented (milestone 4). Fred approved
  the slice 4 implementation plan with bare `tam install` showing usage overview
  (exit 0) and sectioned key-value output for `tam install inspect`. Implemented
  modular `src/install.c` and `src/install.h` in C linking `libtam`. Probes
  `/etc/os-release`, `uname()`, `$PATH` for package tools and privilege tools,
  `/proc/mounts` for root filesystem, `/dev/dri` for graphics devices, and maps
  supported profiles (`arch-hyprland, arch`, `void`, `antix`). Unimplemented
  installer verbs (`plan`, `apply`, `verify`) truthfully report they are not
  implemented yet (exit 1). Updated offline guide `knowledge/install/index.html`
  and golden test snapshots. Command version bumped to `0.5.0`.
- **2026-10-09:** Bare `tam explain` topic listing implemented (0.6.0). Bare `tam explain`
  and `tam explain --pipe` now list available explainable topics grouped with
  summaries and aliases (exit 0) rather than erroring with missing topic argument.
  Miss messages point to `tam explain` and `tam browse`. A multi-phase scaling plan
  for large topic catalogs (domain grouping, TUI pager integration, apropos search,
  corpus-driven metadata) is recorded in [explain-topic-scaling.md](explain-topic-scaling.md).
  Command version bumped to `0.6.0`.
- **2026-10-09:** Subcommand rename to `tam show` and explain quoting (0.7.0).
  Fred requested replacing `tam browse` with `tam show` ("tam show by itself shows
  the index page, just like tam browse does now. I just like 'show' better than
  'browse'. We can keep browse as a topic that tam explain browse can handle").
  `tam show` now serves as the guide subcommand; `tam browse` is retired and
  produces an unrecognized argument error. `browse` and `show` were added as curated
  topics to `tam explain`, mapping to `index.html`. `tam explain` now strips outer
  matching single or double quotes, allowing shell-quoted inputs like `tam explain '|'`
  and `tam explain "|"` (as well as literal quotes `"'|'"`) to resolve cleanly
  to `shell/pipelines.html`. Added pipe symbol `|` to pipelines keywords. Miss diagnostics
- **2026-10-09:** Knowledge architecture, man page strategy, and priorities.
  Fred confirmed: (1) Provide a lightweight `man` wrapper so `man <command>`
  directly opens the hyperlinked `tam` pager; system roff man pages are converted
  to semantic HTML on the fly with cross-references (`SEE ALSO`) transformed into
  interactive hyperlinks for seamless traversal. (2) Prioritize the "Use" track
  first in the knowledge corpus. (3) A clean, space-padded terminal column layout
  is sufficient for table rendering in `src/render.c`. Recorded in milestone 5.
- **2026-10-09:** Milestone 5 implemented (tam 0.8.0). Implemented table rendering
  (`<table>`, `<tr>`, `<th>`, `<td>`) with dynamic space-padded column calculations
  and header underline separators, as well as definition lists (`<dl>`, `<dt>`, `<dd>`)
  with bold terms and indented definitions in `src/render.c`. Implemented standard
  input reading (`tam show -` and `tam explain -`) with interactive terminal control via
  `/dev/tty` in `src/pager.c` and `src/tam.c`. Authored comprehensive "Use" track knowledge
  pages (`shell/index.html`, `shell/jobs.html`, `filesystem/index.html`,
  `filesystem/permissions.html`, `desktop/index.html`, `desktop/workspaces.html`,
  `hardware/resources.html`) and refreshed `index.html` and `welcome.html`. Added
  lightweight `bin/tam-man` wrapper converting roff manual pages on the fly into
  hyperlinked terminal views. Updated test suites (`tests/run.sh` and `tests/guide.sh`)
  and refreshed golden snapshots. Version bumped to `0.8.0`.
- **2026-10-09:** Enhanced manual cross-referencing and `tam man` implemented (tam 0.9.0).
  Implemented Option C: native manual page subsystem in `src/man.c` and `src/man.h`.
  Roff manual pages are resolved via `man -w`, decompressed on the fly, converted to
  semantic HTML via `groff -mandoc -Thtml`, and parsed by an HTML linkifier that
  transforms manual cross references (such as `<b>awk</b>(1)` and `<b>sed</b>(1)` in
  `SEE ALSO` or throughout the manual body) into live `<a href="man:name(sec)">` links.
  Added built-in `tam man [SECTION] PAGE` subcommand and wired `man:` link traversal
  into `corpus_load` so following manual links in the pager immediately renders and
  switches to the target manual page, with full history navigation (`u` to go back).
  Added in-page anchor jumping in `src/pager.c` for table-of-contents headings (`#SEE ALSO`,
  `#SYNOPSIS`). Refactored `bin/tam-man` to delegate cleanly to `tam man` with standard
  man fallback. Updated test suite with `tam man`, section lookups, hyperlinked reference
  assertions, and error handling. Command version bumped to `0.9.0`.
- **2026-10-09:** Development installs under `~/.local/dev` (tam 0.9.1). Fred asked
  to install development builds to a user prefix that comes first on `PATH`, so
  `tam` runs the build under development until it is pinned in
  `tamlinux-packages`. The compiled data directory now precedes the XDG data
  directories in corpus lookup, so each binary renders the corpus installed with
  it rather than a packaged corpus linked into `~/.local/share`. Builds from a Git
  checkout report `git describe` in `--version` (`0.9.1 (dev 1a2b3c4-dirty)`);
  packaged builds report the plain version. The build is redone when `PREFIX` or
  other embedded configuration changes, and `make install` replaces the installed
  corpus instead of merging into it.
- **2026-10-12:** Plan revised for the second generation of work (milestones
  6–9). Following the `tam` help and self-inspection research and requirements
  (T32), the plan now commits to (6) a corpus index replacing the hand-written
  keyword table plus `tam search` as the single search verb, (7) a
  content-depth ladder with fading templates, (8) a read-only self-inspection
  findings layer and check contract, and (9) an opt-in, grounded `ask` surface.
  The strictly-offline identity is amended deliberately and opt-in only: `ask`
  never bundles or starts a daemon and fetches only under interactive consent.
  `tam search` supersedes the `tam explain search` variant in
  [explain-topic-scaling.md](explain-topic-scaling.md), and corpus-driven
  metadata (its Phase 5) is promoted from last to first. The `why`/depth axes
  and a computer-science track remain exploratory and are explicitly excluded.
  This revision is a proposal for Fred's review; the underlying design decisions
- **2026-10-13:** Milestone 6 implemented (tam 0.10.0). Replaced the
  hardcoded `TOPIC_MAP` in `src/tam.c` with a corpus index (`src/index.c`,
  `src/index.h`) generated from HTML page metadata (`<meta name="keywords">`,
  `<meta name="summary">`, `<meta name="level">`, `<meta name="track">`, `<title>`, `<h1>`)
  via `tools/build-index.py` into `knowledge/index.tsv` and `knowledge/index.json`.
  Added `tam search [--json] TERM...` as the single search verb with field-weighted
  ranking, prefix matching, bounded fuzzy suggestions (`Did you mean`), and
  machine-readable JSON output. `tam explain` keeps single-topic semantics and
  resolves multi-word queries through search. Clear miss banners report no-topic
  diagnostics, top candidates, and system manual page suggestions when available.
  HTML parser in `src/render.c` now skips quoted attribute values when detecting
  closing tag delimiters. Development build installed under `~/.local/dev`.
  Command version bumped to `0.10.0`.
- **2026-10-13:** Link navigation enhancement (tam 0.11.0). Implemented
  `Shift-Tab` in `src/pager.c` to circulate backward among links (standard ANSI
  CSI Z / CBT sequence `\033[Z`, plus CSI `1;2Z`, Kitty `9;2u`, modifyOtherKeys
  `27;2;9~`, and Alt-Tab `\033\t`), complementing `Tab` forward navigation and
  retaining `N` as a fallback. Pager status line updated to `Tab/S-Tab link` with
  display-column-aware truncation preventing UTF-8 boundary slicing. Updated
  corpus documentation, man page help text, and test coverage. Version bumped to
  `0.11.0`.
- **2026-10-13:** Forward path navigation enhancement (tam 0.12.0). Implemented
  right arrow (`\033[C`) forward navigation along previously visited paths in
  `src/pager.c`. When arriving at a page using left arrow (`\033[D`) or `u`, the
  referring page is remembered in a forward navigation stack. If no link is
  selected, right arrow proceeds forward toward the tip of an exploration. If a
  link is selected, right arrow follows that link to extend the exploration (or
  branch off). If at the tip of an exploration with no link selected, right arrow
  does nothing. Added automated PTY interactive tests in `tests/run.sh`. Version
  bumped to `0.12.0`.
- **2026-10-13:** Hyperlink display fixes (tam 0.13.0). Fixed two bugs in how
  hyperlinks are displayed: (1) Do not underline the first space in a hyperlink;
  start the underline (and selected highlight) with the first non-space character.
  (2) A hyperlink that wraps lines is treated as a single hyperlink rather than two
  separate hyperlinks, highlighting the continuation of the hyperlinked text on the
  next line rather than ending highlighting at the line break. Tagged each `<a>`
  anchor instance with a unique `link_id` in `src/render.c` and `src/render.h`.
  In `src/pager.c`, merged contiguous link spans sharing `link_id` into a single
  link entry, highlighted all lines of a wrapped hyperlink when selected, and
  skipped leading whitespace in `emit_line` when applying underline or reverse
  video styling. Added automated PTY tests in `tests/run.sh`. Version bumped to
  `0.13.0`.
- **2026-10-13:** In-pager text search, reading telemetry, and static Bash completions implemented (tam 0.14.0). Added in-pager keyword search in `src/pager.c` activated by `/` with interactive search prompt, case-insensitive line search, in-buffer standout hit highlighting, next match (`n`) and previous match (`N`) navigation, and `Esc` highlight clearing (or page navigation clearing). Updated status line reading position telemetry reporting exact line metrics and percentage bounds (`L.../total`, `All`, `Top`, `Bot`, `%`). Retained `N` backward link circulation fallback when no search query is active. Generated static shell completion script for Bash (`completions/bash/tam`) completing fixed subcommands and options with zero dynamic file I/O (Tamlinux supports Bash only; zsh and fish code was omitted). Updated `Makefile` install/uninstall targets and expanded automated PTY interactive tests in `tests/run.sh`. Version bumped to `0.14.0`.
- **2026-10-14:** Milestone 8 implemented (tam 0.16.0). Grew `tam install inspect` into a comprehensive, read-only system diagnostic and health finding engine and established the offline Check Contract. Defined structured finding model (`id`, `severity` in info/warn/error/critical, `summary`, `evidence`, `help_link`) deep-linking directly into Maintain-track guide pages (`maintain/rollback.html`, `maintain/recovery.html`, `maintain/logs.html`, `maintain/power.html`, `maintain/updates.html`). Defined the versioned offline Check Contract schema (`{task_id, name, status, pass, fail, evidence, severity, help_ref, source, schema_version}`) serving as the offline assessment oracle for progression tasks. Implemented the Safe Execution Envelope (`safe_probe_exec`) running fixed read-only whitelisted probes (`findmnt`, `systemctl`, `udevadm`, `pkexec`) under `LC_ALL=C`, bounded timeouts (≤500ms), captured standard streams, detached TTY, and neutralized color, backed by POSIX primitives (`statvfs`, `uname`). Implemented `pkexec` detect-and-degrade rule: detect presence without assuming privilege; on hosts without `pkexec`, gracefully degrade to non-privileged inspection subset and emit a `warn` finding ("privilege tool unavailable: limited inspection"); never spawn interactive `sudo`. Added `tam install inspect --json` for full machine-readable inspection reports, `tam install inspect --check [ID]` and `tam install check [ID]` (`--json` supported) for discrete check evaluation. Updated Bash completions (`completions/bash/tam`) and expanded automated test suite (`tests/run.sh`). Version bumped to `0.16.0`.
- **2026-10-14:** Milestone 9 implemented (tam 0.17.0). Added opt-in grounded question answering CLI surface `tam ask [OPTIONS] <question>` (`src/ask.c`, `src/ask.h`). Implemented pure POSIX socket HTTP/1.1 client connecting to already-running local inference server (e.g. Ollama); strictly honours D53 zero-daemon invariant (never starts, stops, or bundles a background daemon). Implemented RAG over corpus index (`tam_index_search`): retrieves top relevant corpus pages, extracts plain-text excerpts bounded to ≤4 KB, and enforces mandatory `Sources:` citation lines. Grounding miss safety: queries with zero corpus relevance return "Not found in Tamlinux guide." with `Sources: (none)` and suggest `tam search`, preventing hallucinations. Non-interactive pipeline safety: under `--pipe` or non-TTY shells, missing model/server immediately exits with code 2 and exact message `tam: ask requires a local model; run interactively to fetch or start Ollama`. Interactive consent: when connected to server with missing model, prompts user with full disclosure (URL, size, storage path) before download, with `$TAM_ASK_ALLOW_FETCH=false` override. Added `--json` machine-readable output schema. Added static Bash completions for `tam ask` (`--model`, `--server`, `--json`, `--pipe`). Version bumped to `0.17.0`.
- **2026-10-14:** Quick Guide index navigation keybinding planned (Fred's request). Bind backtick (`` ` ``) in the interactive pager (`src/pager.c`) to jump straight back to the Guide root index (`index.html`) from any corpus page, subpage, or manual page, saving the current exploration position to the history stack so users can re-orient to the home index with a single keystroke from any depth.
- **2026-10-14:** Output ergonomics and "Goldilocks" screen budget decided (Fred's request). Non-interactive usage guides and overviews must never spew unbounded output that scrolls critical syntax off a standard 80×24 terminal screen. Refactor bare `tam explain` to display strictly the usage synopsis and navigation pointers (≤15 lines) letting users know a special `tam explain topics` page is available, without dumping the full topic catalog. `tam explain topics` interactively launches inside `tam`'s built-in pager with each topic rendered as a live hyperlink so users can easily select and navigate directly to any topic; under `--pipe` or non-TTY, it outputs clean text. Establish `--terse` for minimal machine tokens emitting one topic slug per line (ideal for `fzf`/scripts) and `--verbose` for exhaustive diagnostics/keywords, while keeping default outputs in the "Goldilocks" just-right zone. Condense `tam --help` to ≤20 lines by consolidating redundant per-subcommand flag variants.
- **2026-10-14:** Milestone 10 implemented (tam 0.18.0). Implemented Quick Guide index navigation keybinding in `src/pager.c`: backtick (`` ` ``) returns immediately to `index.html` from any corpus topic, subtopic, or manual page (`tam man`), saving the current page to the history stack so `u` returns back. Updated pager status line to include `` ` index `` shortcut. Implemented Goldilocks screen budget: bare `tam explain` now strictly emits a concise 13-line usage overview (≤15 lines) pointing users to `tam explain topics` and topic queries rather than spewing the entire 29-topic catalog. Condensed `tam --help` to a 14-line synopsis (≤20 lines). Added `tam explain topics` which interactively launches inside `tam`'s built-in pager with each topic rendered as a live hyperlink (`<a href="...">`) for instant selection and navigation; under `--pipe` or non-TTY, emits clean text catalog. Added dynamic `tam:topics` loader routing in `corpus_load` to support back/forward pager navigation. Added `--terse` modifier (slugs only for `tam explain topics`; compact status for `tam install check`) and `--verbose` modifier (exhaustive diagnostics and keyword arrays). Added Bash completions for `topics`, `--terse`, and `--verbose`. Version bumped to `0.18.0`.
- **2026-10-14:** Milestone 11 implemented (tam 0.19.0). Authored the comprehensive "Maintain" track corpus expansion fulfilling the milestone 8 self-inspection deep-link contracts. Created `maintain/index.html` as the track portal and 5 core subtopics: `maintain/updates.html` (non-disruptive updates and package lifecycle), `maintain/rollback.html` (Btrfs snapshots and generation rollbacks), `maintain/logs.html` (truthful diagnostics and logs), `maintain/power.html` (progressive power ladder and safe display wake), and `maintain/recovery.html` (emergency disaster recovery). Authored Beginner/Intermediate/Expert fading templates with worked examples and completion tasks. Improved topic lookup in `src/index.c` (`tam_index_lookup_alias`) to prioritize exact topic names over keyword aliases. Regenerated corpus index (`knowledge/index.tsv`, `knowledge/index.json`) and golden text snapshots. Updated test suite (`tests/run.sh` and `tests/guide.sh`). Version bumped to `0.19.0`.
- **2026-10-14:** Milestone 12 implemented (tam 0.20.0). Restructured the root guide index (`knowledge/index.html`) into the comprehensive 7-part "The Tamlinux User Guide" table of contents integrating Fred's architectural triad (Using, Maintaining, and Improving your workstation) and the full planned chapter outline from Plan 26. Authored `knowledge/ecosystem/terminology.html` establishing the botanical conceptual analogy (Greenhouse, Pot, Nut, Root-stock, Cultivar) with fading templates. Authored the complete `tam(1)` UNIX manual page (`man/tam.1`) and updated `Makefile` to install it under `$(MANDIR)/man1/tam.1`. Updated `src/man.c` with development fallback paths and `src/tam.c` with direct `tam show topics` and `tam show tam:topics` routing. Regenerated corpus index (`knowledge/index.tsv`, `knowledge/index.json`) and golden text snapshots. Updated test suites (`tests/run.sh` and `tests/guide.sh`). Version bumped to `0.20.0`.
- **2026-10-14:** Milestone 13 implemented (tam 0.21.0). Authored comprehensive "Improve" track knowledge pages empowering users and autonomous AI coding agents to optimize performance, eliminate energy waste, write robust utilities, and understand local AI inference: `knowledge/improve/index.html` (hub page), `knowledge/improve/efficiency.html` (zero-polling architecture, inotify, epoll multiplexing, Wayland compositor event sockets), `knowledge/improve/zram.html` (memory compression with ZRAM, zsmalloc, LZ4 vs zstd tradeoffs), `knowledge/improve/terminal.html` (sub-10ms shell startup latency, Micro editor live disk reload Virtue V11, foot Wayland terminal architecture), `knowledge/improve/scripting.html` (defensive Bash headers `set -euo pipefail`, safe argument `"$@"` forwarding, `tam-*` vs `fred-*` namespace separation Decision D131), `knowledge/improve/toolchains.html` (native C compilation with GCC/Clang and libtam, `-O2` and `-march=native` optimization flags, isolated Git worktrees, `tam-work` scope reservations), and `knowledge/improve/ai-performance.html` (physics of local autoregressive token generation, memory bandwidth bounds, quantization formats Q4_K_M vs FP16, KV cache memory scaling). Applied Beginner/Intermediate/Expert fading templates across core subtopics; updated User Guide Part V links; updated `tests/guide.sh` and `tests/run.sh`; regenerated corpus index (43 entries) and golden snapshots; installed development build under `~/.local/dev`. Bumped version to `0.21.0`.
- **2026-10-15:** Milestone 14 implemented (tam 0.22.0). Added native GNU Info documentation reader (`tam info`) parsing Info manuals (`.info`, `.info.gz`) into semantic HTML with interactive hyperlinked menus, cross-references, and tag-table index seeking. Added dedicated Info pager keys (`n`, `p`, `u`, `t`, `i`), `a`/`s`/`d`/`f` link pad, `bin/tam-info` wrapper, Bash completions, and cross-system `info:` URI resolution. Version bumped to `0.22.0`.
- **2026-10-15:** Milestone 15 implemented (tam 0.23.0). Redesigned `tam explain` to display dynamic topic guides rather than navigating directly to documentation pages (`tam show` remains the direct page navigation tool). Bare `tam explain` dynamically aggregates all keywords across the corpus and launches the built-in pager. Authored dedicated `knowledge/tam.html` (`tam show tam`) detailing C implementation, Makefile targets, compiler chain, and the Develop -> Test -> Run -> Release lifecycle. Version bumped to `0.23.0`.
- **2026-10-15:** Milestone 16 implemented (tam 0.24.0). Decoupled `tam` command binary version (`src/version.h`) from offline knowledge corpus version (`knowledge/version`), allowing both to iterate and diverge independently. Implemented dynamic runtime discovery of corpus version and build ID in `src/tam.c` (`tam_corpus_version`, `tam_corpus_build_id`). Updated bare `tam` intro, `tam --help`, and `tam --version` to report both command and corpus versions. Added `tam hello` and `tam hi` aliases routing to first-run orientation (`cmd_welcome`). Carefully reviewed every page in `knowledge/` and aligned all references to use top-level `tam inspect` and `tam check` (updating `maintain/`, `install/`, `hardware/`, `tam.html`, `welcome.html`, `index.html`). Enriched ecosystem documentation with the botanical Fruit application layer (`knowledge/ecosystem/terminology.html`) and command varieties (`*-nut`, `*-root`, `*`), Fred's 6 Guiding Principles (`knowledge/ecosystem/philosophy.html`), and user alias guidelines (`knowledge/shell/index.html`). Reviewed Fred's private idea notes, filed them into structured idea docs, and recorded their removal. Version bumped to `0.24.0`.
- **2026-10-15:** Command 0.25.0. Added an attention line to the pager: one
  subtly tinted reading line that scrolling and link keys move. Sweeping down
  catches the first link on a line, sweeping up the last; `Enter` follows only
  a link on the attention line or a selected link still on screen.
- **2026-10-15:** Corpus 0.25.0. Added `ecosystem/package-versions.html`,
  which explains how a Tamlinux release pins the exact version of each
  component.
- **2026-10-15:** Command 0.25.1 and corpus 0.25.1. Made the lanes independent
  at release time: the tests read the corpus version from `knowledge/version`
  and discover pages instead of listing them, and the fallback corpus label
  became `unversioned`. The live `tam ask` checks skip, visibly, when no local
  Ollama server is running, instead of aborting the suite. Corpus corrections:
  the package-versions page now names `knowledge/version` as the only corpus
  version authority and describes the user's own configuration generically,
  and the toolchains example uses generic paths.
- **2026-10-16:** Corpus 0.26.0. Added `ecosystem/sddm.html`, which explains
  display managers, login greeters, the Tamlinux native Qt 6 greeter, autologin
  vs manual logout, Wayland session discovery, PAM authentication, and virtual
  console emergency recovery. Bumped corpus version to 0.26.0.
- **2026-10-16:** Corpus 0.26.1. Corrected the SDDM guide following review:
  clarified autologin as a user convenience preference distinct from disk
  encryption, documented /etc/sddm.conf precedence and SessionDir override
  mechanics including /usr/local/share, refined test-mode and headless
  execution notes, and neutralized display manager architecture descriptions.
  Bumped corpus version to 0.26.1.
- **2026-10-16:** Corpus 0.27.0. Added `ecosystem/ttys-and-virtual-consoles.html`,
  which explains terminal architecture across three layers (hardware TTYs,
  kernel virtual terminals/consoles VTs, and software pseudo-terminals PTYs),
  terminal line disciplines (canonical vs raw mode, POSIX signal generation
  Ctrl+C/Ctrl+\/Ctrl+Z/Ctrl+D), controlling terminals and session leaders,
  emergency console switching (Ctrl+Alt+F2/F1), kernel `drivers/tty/vt/`
  architecture (`KD_TEXT` vs `KD_GRAPHICS`), seat management with
  systemd-logind/seatd for unprivileged Wayland compositors, DRM KMS master
  handover (`DRM_IOCTL_DROP_MASTER` and `DRM_IOCTL_SET_MASTER`), and console
  troubleshooting. Cross-linked from User Guide index, ecosystem index, SDDM
  guide, and emergency recovery guide. Bumped corpus version to 0.27.0.
- **2026-10-16:** Command 0.25.2. Extended the HTML entity whitelist in
  `src/render.c` with `larr`, `rarr`, `times`, `le`, `ge`, and `asymp`, so the
  renderer decodes every named entity the corpus uses instead of printing it
  verbatim (finding F5 of the 2026-10-16 corpus audit). Numeric `&#…;`
  references were already decoded; no `knowledge/` page changed. The four
  affected golden snapshots were regenerated and reviewed.
- **2026-10-16:** Command 0.25.2 (renderer layout). Text measurement now counts
  display columns (`dwidth`) instead of UTF-8 bytes, so body, table and cell
  wrapping fill the requested width exactly; a full-width line previously
  stopped one column short for every multi-byte glyph it contained. Wrapping
  no longer inserts a space after an opening bracket, and a token made only of
  sentence punctuation (`.`, `,`, `:`, `)`, …) is kept with the word before it
  and never stranded alone on its own line; the break decision reserves room
  for such a token. Table columns stay aligned under `—`, `→` and `≤`. All 33
  affected golden snapshots were regenerated and reviewed: no line exceeds the
  former count of over-width lines and no page lost or gained content.


- **2026-10-16:** Fred settled how the corpus is written, checked and
  recorded, after a review of how agents had worked on it:
  1. Every statement about Tamlinux traces to a product file, a command's
     output or a recorded decision; general Linux knowledge is not presented
     as a Tamlinux choice; unbuilt work is marked planned. Sources go in the
     session record's `Checked against:` line, not on the page.
  2. The guide teaches the shared-clone, path-claim workflow; worktrees keep
     one short note in `improve/toolchains.html` explaining why Tamlinux's
     repositories do not use them.
  3. A version is spent when it is committed; corrections take a patch bump
     (no change to the rule above).
  4. A note about a missing page is a short file in `docs/plans/corpus/`
     from its template; the queries it records are re-checked when the page
     lands.
  5. Session records keep every required field, record key decisions only
     where the diff cannot show them, and add `Checked against:` and `Time:`
     lines (`work/history/TEMPLATE.md`); tam only for now.
  6. The audit SOP is adopted narrowed (`docs/corpus-audit.md`): about every
     ten changed pages or monthly, by a delegate that did not write the
     pages, never gating a candidate.
  7. Renderer goldens move to fixture pages; corpus pages are checked for
     properties and by the corpus checker instead of per-page snapshots.
  8. A corpus checker and the fixture tests are delegated to opencode, the
     audit fixes to agy; Claude wrote the authoring guide.
  Fred is called the developer of Tamlinux, never another title. The
  authoring guide is `docs/corpus-authoring.md`.
- **2026-10-16:** Corpus 0.27.1. Fixed the 2026-10-16 audit findings: the
  desktop keybinding table now matches the Tamlinux bindings; `tam install
  plan`, `apply` and `verify` are marked planned and `tam install inspect`
  is replaced by `tam inspect`; worktree guidance is replaced by the
  shared-clone, path-claim workflow, with one note on why; LaTeX and internal
  decision identifiers are removed; the terminology table names Hyprland as
  current and Sway as planned; smaller corrections to examples, names and
  wording. Finding F4 (session names) was withdrawn: the page was already
  right. `make test-corpus` and `make test` now run the corpus checker
  (`tools/lint-corpus.py`) and its tests, and `make test-command` and `make
  test` run the renderer goldens (`tests/render.sh`).
- **2026-10-16:** Command 0.26.0. (1) Replaced the bare `char **history` and
  `char **forward` arrays in `src/pager.c` with `nav_state_t` (`{ href, top,
  cursor_line }`), recording the viewport and attention-line position before
  following any page or intra-page `#anchor` link and restoring them on back
  (`u`/Left Arrow) and forward (Right Arrow) navigation while keeping
  `selected = -1` so Right Arrow traverses forward history until a link is
  explicitly selected. (2) Added numeric and `all` depth level synonyms
  (`0`|`all` for all levels, `1`|`beginner`, `2`|`intermediate`, `3`|`expert`)
  in `src/depth.c`, `src/depth.h`, and `src/tam.c` across `--level` and
  `?level=` for `tam show`, `tam explain`, and `tam explain topics`, with
  matching Bash completions and `man/tam.1` documentation. (3) Fixed
  punctuation joining in `src/render.c` (`layout_flow`, `cell_wrap`, and
  `peek_following_punct`) so tokens starting with `,.;:!?%)]}` only attach
  without a space when no whitespace separated them from the previous token in
  the HTML source (preserving the space in `<code>git add .</code>` while
  keeping `<code>x</code>.` joined). Bumped command version to `0.26.0`.
- **2026-10-16:** Command 0.27.0. Retired legacy `1`–`9` hyperlink jumping in
  `src/pager.c` and bound keys `0`, `1`, `2`, `3` inside the interactive pager
  to switch the current page's reading depth (`all`, `beginner`, `intermediate`,
  `expert`), pushing navigation state onto history and reporting status when a
  page is already at the requested depth or does not offer it. Updated
  `man/tam.1` and `tests/run.sh`, and bumped command version to `0.27.0`.
- **2026-10-16:** Command 0.28.0 and Corpus 0.28.0. Added deterministic
  build-time Git derivation (`git_page_revision()`) in `tools/build-index.py`
  computing each page's commit count (`git rev-list --count HEAD --
  knowledge/<page>`) and latest commit timestamp (`git log -1 --format=%cd
  --date=format:%Y-%m-%d %H:%M -- knowledge/<page>`), storing `rev` and
  `updated` in `knowledge/index.tsv` and `knowledge/index.json` without editing
  HTML source files. Updated `src/index.c`, `src/depth.c`
  (`tam_depth_apply_rev()`), and `src/tam.c` (`read_corpus_page()`) so every
  corpus page displays `Rev <N> Last updated <YYYY-MM-DD HH:MM>` as a document
  footer before `</body>` and in `tam explain topics --verbose`. Bumped command
  and corpus versions to `0.28.0`.
- **2026-10-17:** Corpus 0.29.0. Added `knowledge/maintain/boot-recovery.html`
  to explain how firmware fallback entries, alternate kernels and initramfs
  images, snapshot boots, virtual consoles and external rescue media differ.
  Linked the page from the maintenance and guide indexes and the existing boot
  and emergency-recovery pages. Added the boot and rescue source-authority row
  to `docs/corpus-authoring.md`; regenerated the searchable index.
- **2026-10-20:** Command 0.33.0 and Corpus 0.35.0 (minor): Added native `tam tldr`
  command-example subsystem (`src/tldr.c`, `src/tldr.h`, `bin/tam-tldr`),
  discovery and A–Z/platform index browser (`tam:tldr`, `tam:tldr:list`,
  `tam:tldr:keyword`, `tam:tldr:open`), both-form option placeholder rendering
  (`[-s|--long]`), hyperlinked `See also:`/alias/`man:` cross-references, top
  breadcrumb bar navigation (`Guide > tldr pages > <cmd>`), and the AI-curated
  Tamlinux subset of English upstream `tldr-pages` under `knowledge/tldr/`
  with `tools/build-tldr-index.py`.
- **2026-11-01:** Command 0.48.1 (patch): Hyperlinked manual section numbers and
  content names (`tam:man:section?section=<N>`) in the `tam man` landing page's
  Section guide table (`src/man.c`), enabling scrolling to or tabbing across
  sections to highlight and follow them directly into each section index without
  interactive prompt dialogs.
- **2026-11-02:** Command 0.48.2 (patch): D221 visible level labels
  `1: novice` / `2: learner` / `3: expert` (`src/depth.c`, `src/depth.h`,
  `src/tam.c`, man page and completions), with beginner/intermediate kept as
  parser aliases.
- **2026-11-06:** Command 0.49.0 (minor): Hidden difficulty level text notices:
  displays right-aligned hiding notices ('Hiding novice text (01 show)', 'Hiding
  learner text (02 show)', 'Hiding expert text (03 show)') in subdued style on
  line with level color highlighting ('novice' green, 'learner' yellow, 'expert'
  magenta) when displaying a single difficulty level on multi-level pages.
- **2026-11-02:** Corpus 0.63.0 (minor): D221 pilot pages with embedded learning
  paths, `knowledge/paths.json`, pilot-only novice/learner anatomy hard-errors,
  restored `enforce_tracks`, and guide-root level `novice`.
- **2026-11-02:** Corpus 0.64.0 (minor): After pilot acceptance, migrate path
  neighbors `shell/index`, `shell/jobs`, `filesystem/index`, `maintain/index`
  and `maintain/rollback` to Novice/Learner anatomy with embedded path links.
- **2026-11-02:** Corpus 0.65.0 (minor): Migrate Desktop basics
  (`desktop/index`, `meta-key`, `workspaces`) and Healthy diagnostics
  (`hardware/networking`, `maintain/logs`, `learn/documentation`); register
  both paths in `paths.json` and expand anatomy hard-enforcement.
- **2026-11-02:** Corpus 0.66.0 (minor): Migrate Desktop voice, Everyday
  desktop tasks (`use/desktop/*`), and Recovery and boot (`maintain/recovery`
  through `checkpoint`); register three paths and expand hard-enforcement.
- **2026-11-02:** Corpus 0.67.0 (minor): Migrate Improving track plus
  `hardware/resources`; register Run lean and Improve your tools paths.
- **2026-11-02:** Corpus 0.68.0 (minor): Migrate five ecosystem goal paths
  (atoms→bits, gates→machine, cables/protocols, display/GPU, how software
  runs); twenty pages.
- **2026-11-02:** Corpus 0.69.0 (minor): Add C11 language guide page
  (`knowledge/ecosystem/c11.html`); register Systems programming in C11
  in `paths.json`; expand D221 hard-enforcement.
- **2026-11-02:** Corpus 0.70.0 (minor): Migrate final D221 batches
  (session/desktop, understand-design, terminal stack, guide leftovers).

### 2026-11-15 — Offline Arch Wiki integration (command 0.60.0 / corpus 0.93.6)

Added native `tam archwiki`, `archwiki:PAGE`, and `tam:archwiki*` support (`src/archwiki.c`, `bin/tam-archwiki`) reading offline `arch-wiki-docs` HTML (`/usr/share/doc/arch-wiki/html/en` or `$TAM_ARCHWIKI_DIR`), and linked `Arch Wiki` from `knowledge/index.html` and `knowledge/help/documentation.html`.

### 2026-11-14 — Subject library (command 0.57.0 / corpus 0.90.0)

The developer approved subjects first, targeted editorial repair, four reader
entrances, and a clean page-address break. See [subject-library.md](subject-library.md).

### 2026-11-21 — Network setup and discovery curriculum (corpus 0.105.0)

The developer approved the "Foundations + Avahi" tranche of
[network-setup-curriculum.md](network-setup-curriculum.md): a three-level
Avahi/Zeroconf teaching page, five setup pages, the `network-setup` goal path,
two hubs, seven glossary entries, and RFC 6762/6763 bibliography entries. This
tranche is corpus content only; the performance, protocols and development
tranches remain separate plans.

### 2026-11-21 — Internet protocol stack curriculum (corpus 0.106.0)

The developer asked for a zero-to-expert explanation of networking and for
every prose IPv4 or IPv6 mention to link to the correct glossary page. See
[internet-protocol-stack-curriculum.md](internet-protocol-stack-curriculum.md):
a six-page stack series with a hub and goal path, two address-family glossary
pages, four RFC entries, and the linking pass. This is corpus content only;
installation and release remain developer-directed.

### 2026-11-24 — Hub browser redesign (command 0.69.0 / corpus 0.120.1)

The developer approved a first-principles review of `tam:hubs`: eight root
subject homes, named as the canonical tracks with the systems hub renamed
Systems and administration, organized into Using your system and
Understanding computing. An aside explains hubs, paths and topics. The Guide
index second grouping became Explore hubs, Learn step by step, Browse topics,
All pages A-Z, Glossary of terms and Bibliography; Search stays in the
keybinding table. See [subject-library.md](subject-library.md).

### 2026-11-24 — Numbers in computers (corpus 0.121.0)

The developer asked for a learning path covering numeric systems, number
representation in binary memory, decimal fractions, scientific notation,
analog-to-digital approximation and fast linear algebra, with a comprehensive
glossary. The approved shape is a `programming/numeric/` subhub with five
three-level teaching pages, a five-stage `numeric-systems` path, and glossary
entries for the relevant terms. This is corpus content only; command version,
stage promotion and installation remain separate developer-directed actions.

### 2026-11-24 — Numeric glossary section (corpus 0.122.0)

The developer asked for a numeric glossary section with entries for 8-bit,
32-bit and 64-bit, and an explanation of why 32-bit and 64-bit programs
exist. The approved shape is a generated 0–9 hub: digit-leading titles file
under `glossary/numeric/`, and the top glossary index gains a 0–9 section.
The entries explain value ranges, pointers, ABI, instruction-set modes,
libraries and compatibility. This is corpus content and tooling; command
version, stage promotion and installation remain separate developer-directed
actions.

### 2026-11-24 — Numeric path question italics (corpus 0.122.1)

The developer asked to italicize the questions on the numeric-systems path.
The five checkpoint question summaries now use `<i>` like the other quiz
pages. This is a corpus correction; command version and stage promotion are
unchanged.

### 2026-11-24 — Botanical analogy wording (corpus 0.122.2)

The developer asked to change "Plant names used in Tamlinux" to
"Botanical analogy used in Tamlinux" on the whole-system page and through
the corpus. The terminology page, design hub, glossary cross-links and
related descriptions now call host, rootstock, bud, scion, cultivar and
fruit a botanical analogy. Horticultural definitions of the individual
words remain as explanations. This is a corpus correction; command version,
stage promotion and installation remain developer-directed.

### 2026-11-24 — Web development series (corpus 0.123.0)

The developer asked for a JavaScript and web development series that takes a
reader with no background to an expert full-stack web developer. The approved
shape is a Programming > Web development hub with ten level-tagged teaching
pages, a five-stage `web-development` goal path with a capstone, thirty
glossary pages, five bibliography entries and `web.novice`, `web.learner` and
`web.expert` skills. Worked examples were captured from real Node.js, npm and
Python runs on 2026-11-24. This is corpus content only; command version, stage
promotion and installation remain developer-directed.

### 2026-11-24 — Welcome page and intro-first layout (corpus 0.124.0)

The developer asked for a better welcome introduction that starts directly
after the breadcrumb with `Hello!`, the Tamlinux performance sentence and
`get started | get help`, with no duplicate `Welcome to Tamlinux` heading. He
asked that page headings which merely repeat the breadcrumb be removed across
the corpus, that intro paragraphs be well written, and that topic pages follow
an intro then novice, learner and expert sections. The welcome page is the
single exception: one shared intro that every reader always sees. He chose
whole-corpus application when asked about scope.

The welcome page now opens as requested and links to the subject hubs, paths,
skills map, glossary, bibliography and help. All 1,442 non-root pages lost the
body `<h1>` that repeated their breadcrumb; the root index keeps its heading
because it has no breadcrumb. Templates, the pedagogy and authoring rules, the
glossary hub generator and the guide test now teach and preserve the pattern.
This is corpus content only; command version, stage promotion and installation
remain developer-directed.

### 2026-11-24 — Windowing systems series (corpus 0.125.0)

The developer asked for a series on X11 and windowing systems: the history of
windowing operating systems, a comparison of X11 and Wayland and of windowing
on other operating systems, why Linux moved away from X11 and Wayland's
technical advantages, and how GNOME, KDE and other widget and UI systems work
and what is available on Linux. When asked about shape, he chose the Desktop
hub and the full series. The result is a Desktop / Windowing systems hub with
eight three-level teaching pages, the four-stage `windowing-systems` goal path,
25 glossary pages, nine bibliography entries and `windowing.novice`,
`windowing.learner` and `windowing.expert` skills. Session-check examples were
captured from a read-only command run on the live graphical session. This is
corpus content only; command version, stage promotion and installation remain
developer-directed.

### 2026-11-26 — GHASH glossary title (corpus 0.134.1)

The developer asked for the GHASH glossary title to say what the acronym
stands for. The title and breadcrumb now read "GHASH (Galois Hash)", matching
the `Acronym (Meaning)` convention used across the glossary. The summary and
keywords carry the expansion, so Search reaches the page by its full name as
well. NIST SP 800-38D defines the hash function within GCM over a binary
Galois field, and cryptographic references name it the Galois hash. This is a
corpus correction only; command version, stage promotion and installation
remain developer-directed.

### 2026-11-26 — Corpus-wide quality review (corpus 0.134.0)

After the pilot, the developer approved the curated shortlist of ten new
glossary pages: IP (Internet Protocol), UI (User Interface), Unit interval
(keyword `ui`), Core network, Capability discovery, Mobile paging, D-Bus,
Direct-to-device, Measurement and Interoperability. A read-only inventory of
1,714 pages was refreshed after the pilot and the new pages were added,
giving 1,724 pages and 1,221 glossary pages.

The corpus-wide pass used two reviewed rules. First, links whose sense did
not fit were retargeted or removed: generic UI links moved to the user
interface or unit-interval page, protocol-sense IP links moved to the
protocol page while address-sense IP links stayed on the IP address page,
D-Bus links stopped pointing at the hardware bus page, non-electrical
Current links were dropped and the Emacs Meta link was removed. Fontconfig,
glyph and theme anchors were retargeted to their own pages. In all, 104
link changes were applied across 92 pages.

Second, first uses of technical terms were linked conservatively: 611 links
across 342 pages, capped at four new-term links and two existing-glossary
links per page. Navigation, code, authored sample output, tables, lists,
metaphors and later mentions were excluded. Nine reviewed candidates were
dropped during inspection, including library-card and snapshot-date
metaphors, `packets of light` and a verb use of `process`.

The unverified RCS claim that UP 4.0 requires encryption by default unless
local regulation prohibits it remains in place: the cited bibliography
supports `UP_4.0` and RCC.16 MLS/HPKE but not that exact statement. Corpus
checks passed; command version, stage promotion and installation remain
developer-directed.

### 2026-11-25 — Corpus quality review pilot (corpus 0.133.2)

The developer asked for a careful review of every page in the tam knowledge
corpus: find information that is wrong, confusing or contradictory; remove
links where the glossary sense does not fit; link first uses of technical
terms; and add missing glossary pages. Before writing any new page, this
pilot read all fourteen Systems / Mobile communications texting pages and
built a read-only inventory of 1,714 pages, 1,211 glossary pages and 10,216
glossary links. The pilot had no anchor mismatches or wrong-sense links in its
existing glossary links. Of 92 first-use candidates, a conservative subset
was linked to existing glossary pages; terms whose glossary definition
carries a different sense, such as Core, Session, Capability, Filter and
Service, were deliberately left alone. Two confusing or inaccurate
statements and a spelling error were corrected. The RCS claim that UP 4.0
requires encryption by default unless local regulation prohibits it is not
supported by the cited bibliography and was left in place for the developer
to decide. New glossary pages await approval of a curated shortlist. Corpus
checks passed; command version, stage promotion and installation remain
developer-directed.

### 2026-11-25 — Glossary acronym title cleanup (corpus 0.133.1)

The developer asked for a careful pass over glossary titles so that every
acronym entry uses `Acronym (Meaning)` rather than `Acronym - Meaning`, giving
MAC (Message Authentication Code) as the example. A script checked all
glossary page titles and breadcrumbs, found 107 entries using the wrong
separator and converted each title and breadcrumb. The one title with a
parenthesized qualifier in its expansion, UTF-8, became
`UTF-8 (Unicode Transformation Format, 8-bit)`; the dual-name BPF / eBPF
entry was reviewed and left as an intentional paired title. A repeated audit
found no wrong-format separator and no breadcrumb mismatch. `make corpus`
regenerated the glossary hubs and corpus indexes. This is a corpus correction
only; command version, stage promotion and installation remain
developer-directed.

### 2026-11-25 — Texting and mobile messaging curriculum (corpus 0.133.0)

The developer asked for a series of pages that starts with no prior knowledge
and reaches PhD-level understanding of cell phone technology and instant
texting. The pages must include glossary entries for SMS, MMS and RCS, with
acronym titles in the form `Acronym (Written Out)`. When asked about the two
design choices, he chose Systems > Mobile communications as the subject home
and the full practical messaging set as the scope. The result is a Systems /
Mobile communications hub, a texting subhub, twelve three-level teaching
pages, the six-stage `texting` goal path, 47 new glossary pages and one revised
entry, 28 bibliography sources and `texting.*` skill cells. The requested
titles and breadcrumbs spell out each acronym, and RCS end-to-end encryption is
bounded to person-to-person conversations in the current GSMA specification.
Teaching examples are sandboxes with labelled sample or simulated output; the
series configures no phone service, SIM, network setting or messaging app.
`make corpus`, `make corpus-and-test`, `make check-repo`, the coverage report
and reader spot checks pass. Live-corpus `whatis` resolves SMS, MMS, RCS and
related names to their own glossary pages. This is corpus content only;
command version, stage promotion and installation remain developer-directed.

### 2026-11-25 — Email systems curriculum (corpus 0.132.0)

The developer asked for a series about email: what a mail server is and how it
works, glossary pages for POP, SMTP, IMAP, JMAP and other relevant email
protocols and standards, the correct `Acronym (Written Out)` title format, the
client/server distinction, thorough DNS and anti-spam coverage, and glossary
pages for spam, white list and related terms. When asked about the two design
choices, he chose Networking > Email as the subject home and the practical full
set of standards as the scope. The result is a Networking / Email hub, ten
three-level teaching pages, the five-stage `email` goal path, 37 new and one
revised glossary entry, 24 bibliography sources and `mail.*` skill cells.
Teaching examples are sandboxes with labelled sample output; the series
installs or configures no mail software. `make corpus`, `make corpus-and-test`,
`make check-repo`, the coverage report and reader spot checks pass. Live-corpus
`whatis` resolves SMTP, POP, IMAP, JMAP, MX record, spam, allowlist and related
names to their own pages while MX Linux stays reachable. This is corpus content
only; command version, stage promotion and installation remain
developer-directed.

### 2026-11-25 — OLAP glossary title (corpus 0.131.1)

The developer asked for the OLAP glossary title to state what the acronym
stands for. The title and breadcrumb now read "OLAP (Online Analytical
Processing)". The summary carries the capitalised expansion and the keywords
include the full phrase. This is a corpus correction only; command version,
stage promotion and installation remain developer-directed.

### 2026-11-25 — OAuth glossary page (corpus 0.131.0)

The developer first asked for an Oath page, then corrected the name to OAuth and
asked for the authentication and authorization system's history, the difference
between Oauth1 and Oauth2, and links from pages mentioning Oauth. The corpus uses
the standard spelling OAuth. The new glossary page explains that OAuth delegates
authorization without sharing a password and that OIDC adds authentication. It
traces the work from 2006 through OAuth Core 1.0, the 1.0a security revision,
RFC 5849 and RFC 6749, then contrasts OAuth 1.0 request signing with OAuth 2.0
bearer tokens. The first visible OAuth mention on each existing teaching,
glossary and path page now links to the entry. This is a corpus addition only;
command version, stage promotion and installation remain developer-directed.

### 2026-11-25 — OLTP glossary acronym (corpus 0.130.2)

Following the ACID correction, the developer asked for the same treatment on
`glossary/o/oltp.html`. The title and breadcrumb now read "OLTP (Online
Transaction Processing)". The intro says O and L form Online, T stands for
Transaction and P for Processing; each level explains those parts and how
they shape an interactive, latency-sensitive workload. This is a corpus
correction only; command version, stage promotion and installation remain
developer-directed.

### 2026-11-25 — ACID glossary acronym (corpus 0.130.1)

The developer asked for the acronym on `glossary/a/acid.html` to be written
out in parentheses in the glossary title and for the page to explain what
A, C, I and D stand for. The title and breadcrumb now read "ACID (Atomicity,
Consistency, Isolation, Durability)". Each level gives the four names and
their meaning, with a bank-transfer example for the Learner and mechanism
detail for the Expert. This is a corpus correction only; command version,
stage promotion and installation remain developer-directed.

### 2026-11-25 — Database glossary discoverability (corpus 0.130.0)

The developer asked for the SQLite page to be moved or added to the glossary,
and the same for PostgreSQL and MySQL, so all three names are discoverable
through `whatis` in the tam pager. The teaching pages stay in their canonical
Programming / Databases home. Separate glossary entries now carry each name,
with first-use and New words links from the matching teaching page. The pager's
`w` / `whatis:` prompt resolves each name to its own glossary entry. This is a
corpus-only change; no database software is installed, and command version,
stage promotion and installation remain developer-directed.

### 2026-11-25 — Databases and data storage curriculum (corpus 0.129.0)

The developer asked for pages on SQLite and IndexedDB in the `tam` knowledge
corpus, then for a series on database programs and data storage techniques
featuring influential open source databases such as SQLite, PostgreSQL and
MySQL, plus GraphQL, non-SQL databases and storage for very large data sets.
He approved the full-series shape, including a hub, teaching pages, a goal
path, glossary, sources and skills, with the instruction “Make it so.”

The new canonical home is `knowledge/programming/databases/`, linked from
Programming and from Files and storage. Ten pages carry a Novice idea, a
Learner sandbox exercise and an Expert reference. The `databases` goal path
has five stages with checkpoints and one capstone. All command-like examples
are teaching simulations; scripted output is described as sample data, and no
database software is installed. Corpus-only work; command version, stage
promotion and installation remain developer-directed.

### 2026-11-25 — Timescales troubleshooting guidance (corpus 0.128.2)

The Learner section on computer timescales showed CPU frequency and DRM
connector commands but had no recovery guidance. Add concise explanations for
unavailable CPU frequency fields and connector-specific paths. The anatomy
warning was valid; the corpus check now has the missing guidance. This is a
content correction only; command version and Tamlinux stages remain unchanged.

### 2026-11-25 — Restore goal-path structure (corpus 0.128.1)

The corpus-wide sandbox migration moved goal-path stage headings and links into
Expert while leaving checkpoint quizzes in Learner, and removed the capstone
headings and folded solutions. The path validator correctly rejected these
pages because it binds each checkpoint to the stage that precedes it and
requires one capstone. Restore the complete stages and capstones in Learner;
convert the recovered command transcripts to simulated sandboxes. The corpus
build passes for all 1,493 pages. This is a content correction only; command
version and Tamlinux stages remain unchanged.

### 2026-11-25 — Corpus-wide interactive examples (corpus 0.128.0)

The developer asked to review static Worked examples across the corpus and
make computer-use examples interactive. Learner walkthroughs now use the
simulated sandbox with a goal, progressive hints and fallback. All 229 pages
in scope have sandboxes; each declares novice, learner and expert sections.
The opening paragraphs were reviewed, with seven overlong openings shortened.
Advanced illustrative commands remain static in Expert sections where the
corpus rules allow them. The authoring and pedagogy guides now document this
contract. This is corpus content only; command version and stage promotion
remain unchanged.

### 2026-11-25 — Kernel lifecycle and interrupts (corpus 0.127.0)

The developer asked to explain on the kernel page how the kernel starts and
stops, describe its basic loop and handoff to other processes, add pages about
interrupts and link them from there, review the sandbox examples for real
teaching value, and remove text left over from before the sandbox arrived. He
chose a hub with two three-level teaching pages plus a glossary entry, a
revised sandbox that reads uptime, shell PID and interrupt counts, and a
conceptual explanation of start and stop with links rather than runnable
shutdown commands. The revised sandbox drops the uname exercises. New
`interrupts.*` skills were registered. This is corpus content only; the
command version, stage promotion and installation remain developer-directed.

### 2026-11-24 — Interactive kernel sandbox pilot (corpus 0.126.1)

The developer asked to change the Worked example on
`knowledge/systems/kernel-and-processes.html` and other pages into an
interactive sandbox where the commands can be typed. When asked, he chose a
single-page pilot, the existing simulated `<tam-sandbox>` rather than a real
shell, and replacement of the captured transcript rather than keeping both.
The pilot replaces the static session with a sandbox that answers `uname -s`,
`uname -r` and `printf '%s\n' "$$"`, with a goal, progressive hint and
fallback. The static exercise and its sample output remain visible to pipe
readers through `<tam-init>`, and the capture date caveat stays in the
surrounding text. No command code, staging or installation changed.

### 2026-11-24 — Linux glossary page (corpus 0.126.0)

The developer asked for a glossary page for Linux that explains its history,
the distributions available today, how the kernel is developed, and how the
other parts of a complete system are put together by organizations and
individuals. The new three-level entry covers the 1991 origin and GNU tools,
the main distribution families with links to the existing reference pages,
the maintainer and merge-window development model, and the layers and owners
above the kernel. Cross-links were added from the distro glossary entry and
the Operating Systems Reference. This is corpus content only; command version,
stage promotion and installation remain developer-directed.

### 2026-11-24 — Own compositor plan (corpus 0.122.3)

The developer said Tamlinux is writing its own compositor and does not plan
to use Sway or wlroots, and asked for corpus pages that state Tamlinux plans
to be updated. The product plan names `tam-pane` as the selected compositor
with integration later, while Hyprland remains in use. The corpus now says
that in its plan statements across the compositor page, the whole-system
page, About, the learning paths and the desktop and hardware pages. Sway and
wlroots remain only as peer projects, generic technical examples or explicit
statements that they are not planned. The corpus-authoring source table now
points at the current product plans. This is a corpus correction; command
version, stage promotion and installation remain developer-directed.

- **2026-12-02:** Command 0.76.2 (patch): Stage and verify only the native tam-pane desktop for Northern Torch.
- **2026-12-21** — Command 0.94.5 (patch): prefer versioned Lua 5.5 for bootstrap and explicitly use it in nested builds, with the trusted native lib64 pkg-config directory before lib. Gentoo can keep its default Lua 5.4.
- **2026-12-21** — Command 0.94.6 (patch): include `/usr/lib64/pkgconfig` before `/usr/lib/pkgconfig` in Grow's `PKG_CONFIG_LIBDIR` for Gentoo amd64 multilib component builds.
- **2026-12-21** — Command 0.95.0 (minor): detect Gentoo/OpenRC (including single-quoted `ID='gentoo'`), inspect target Portage VDB (`/var/db/pkg/<category>/<pf>/CONTENTS`) strictly inside the target root with merged-usr alias support, reject wrong init (`run/systemd/system`, `sys-apps/systemd`) while allowing `sys-apps/systemd-utils`, fall back to `libelogind` in Gentoo build probes, and keep mutating/unsupported actions blocked across `main.lua` and `transaction.lua`.
- **2026-12-21** — Command 0.95.1 (patch): separate shared OpenRC init checks (`openrc_init_problems`, `openrc_service_enabled`) from Alpine `apk` and Gentoo Portage checks in `preflight.lua`, add `gentoo_openrc_service_commands()` (`dbus` and `elogind` only, no `setup-devd` or `/etc/init.d/polkit`), and detect merged-usr `/usr/bin/openrc` in `session.lua`.
- **2026-12-21** — Command 0.96.0 (minor): enable Gentoo/OpenRC guided Grow (`guide`, `sources`, `build`, `verify`, `deps`, `transaction`), validate configured Gentoo mirrors (`--pkg-url` over `http://`, `https://`, or `file://`) with independent public Git fetch and no upstream fallback, reject `local`/`media`/`chop`/`pack-media`/`serve`, isolate non-Arch build caches under `<work>/cache/<rootstock>`, add bounded `--jobs N` (auto-capped at 2 on `<= 2560 MiB` RAM), handle stock Gentoo `/etc/issue` via `agetty_issue`, and add reversible OpenRC `NetworkManager` handover (`gentoo_network_commands`).
- **2026-12-21** — Corpus 0.174.1 (patch): add offline Gentoo OpenRC installation help (`docs/install-help.txt` topic 8 and bootstrap pointer) covering live boot through desktop, mirror misses (no upstream fallback, Portage network caveat), Lua 5.5 coexistence, `b43-firmware`, unsupported actions, OpenRC desktop services, reversible `NetworkManager` handover, and recovery/removal; update Volume 0 `knowledge/tamlinux/install.html` with a Gentoo bootstrap paragraph and corrected rootstock-gate statements matching `ab586e8`; expand `tests/grow/test_help.lua`.
- **2026-12-21** — Command 0.96.1 (patch): remove redundant `/distfiles` suffix from `GENTOO_MIRRORS` in `grow/lua/tam_grow/guide.lua`, `grow/lua/tam_grow/main.lua`, `docs/install-help.txt`, and `tests/grow/test_guide.lua` (Portage appends `/distfiles/` automatically for HTTP mirrors), and correct `sys-apps/b43-fwcutter` to `net-wireless/b43-fwcutter` in `docs/install-help.txt`.
- **2026-12-22** — Command 0.96.2 (patch): Gentoo preflight no longer requires `xdg-desktop-portal-gtk`; Tamlinux's own portal serves file selection.
- **2026-12-22** — Command 0.96.3 (patch): Grow verify accepts a Gentoo system without a browser.
- **2026-12-22** — Command 0.97.0 (minor): `grow/start.sh` is the first step on a live system. It finds the rootstock, a USB drive or network, and Lua; `grow/drive.lua` then partitions a named drive, places a minimal glibc Gentoo and installs Limine. Grow verify requires a browser on Gentoo again.
- **2026-12-22** — Command 0.98.0 (minor): `grow/start.sh grow` runs on the prepared system: Lua 5.5, package recipes, `tam-moon`, the guided install and the desktop's services. `prepare` leaves `tam-bud` in `/opt/tam-bud` and no longer sets `USE`, which had made Portage compile Qt.
- **2026-12-22** — Command 0.99.0 (minor): `prepare` installs `grow/limine-menu.sh` as a Gentoo kernel hook. It lists each kernel that has its initramfs and modules, newest version first, and copies the settings of the first entry in `limine.conf`. A USB folder reaches Portage as a plain path to `distfiles`, because Portage cannot fetch `file://` source files. Lua also comes from the chosen source. The Alpine help uses `BOOTLOADER=limine`.
- **2026-12-23** — Command 0.99.1 (patch): `prepare` checks signatures with `gpg --no-autostart`. The agent it used to start kept the new drive in use, so a second `prepare` after a failure stopped at partitioning. `start.sh` discards what `mount` prints while it looks for a USB folder; a journal warning had become part of the folder's name.
- **2026-12-23** — Command 0.99.2 (patch): with a chosen mirror or USB folder, Grow runs `emerge` in a private mount where that is the only site for prebuilt packages, with `verify-signature = true`. `PORTAGE_BINHOST` only added a site: Portage still used Gentoo's own and took the newest build of either, so it could pass over the chosen source. The user's settings are not changed.
- **2026-12-23** — Command 0.99.3 (patch): when `latest-stage3-amd64-openrc.txt` has no valid signature, `prepare` reads `latest-stage3.txt`, which must be signed too. Gentoo's site served the first one unsigned for a while on this date.
- **2026-12-22** — Command 0.98.6 (patch): Grow fetches again when the `tamlinux` clone from an earlier install lacks the requested revision, so `grow/start.sh grow --ref HASH` can update a system.
- **2026-12-22** — Command 0.98.5 (patch): on Gentoo, `grow/start.sh grow` adds the user to `video`, so the brightness keys work, and adds a login script that turns on software drawing when a GeForce 9400M is the only graphics card.
- **2026-12-22** — Command 0.98.4 (patch): on Gentoo, preflight and `tam grow verify` report a missing icon font (`media-fonts/symbols-nerd-font`).
- **2026-12-22** — Command 0.98.3 (patch): pin the `tam-alot` corpus 0.188.0 (`962ec07`) in `source-build.json`. Grow requires the Tamlinux lock to name the same revision, so move both together.
- **2026-12-22** — Command 0.98.2 (patch): Portage no longer flushes the drive after every package during `prepare` and `grow`. Small packages went from about 80 to 14 seconds on a slow USB stick.
- **2026-12-22** — Command 0.98.1 (patch): `grow/start.sh` sets umask 022. Under 077 Portage could not read its signing keys. Writes to slow USB drives are batched, and ext4 no longer fills its tables in the background.
- **2026-12-23** — Command 0.104.0 (minor): `image build` and `image restore` accept Alpine (`tam_rootstock/alpine.lua`), and Grow runs on Alpine inside an image build. apk installs the base system into an empty folder. An apk commit hook copies the kernel and initramfs under release names for the Limine menu. Chromium is repacked without GTK with the `tamlinux` recipe, signed by a key that is removed again.
- **2026-12-23** — Command 0.103.0 (minor): `image build` and `image restore` work for Arch (`tam_rootstock/arch.lua`). Arch needs `--local-packages`, the built `chromium-tamlinux` and `ibus-tamlinux`, and Grow runs on Arch only inside an image build. Kernels and initramfs are named by version, so pacman hooks replace mkinitcpio's. Preflight requires `tam-pane-portals.conf` under `/etc`, where it looked for it under `/usr` and so refused every native-browser system.
- **2026-12-23** — Command 0.102.5 (patch): Grow's administrator steps work for an ordinary user on a text console on Arch. `tam_grow.elevate` starts `pkttyagent` before `pkexec`, whose own prompt has the right password refused there. On a first installation, the root step loads `ffi` from the stage it installs. The desktop is unchanged.
- **2026-12-23** — Command 0.102.4 (patch): `image build` on Gentoo writes `/etc/portage/env/tam-bud-firmware`, so Portage installs `linux-firmware` without the Qualcomm, data center, Marvell and QLogic parts that Arch does not install by default. AMD microcode stays. `prepare` and `grow` are unchanged.
- **2026-12-23** — Command 0.102.3 (patch): Grow no longer requires the GTK portal on Void, and installed verify requires Tamlinux's file picker on Alpine and Void. On Alpine an installed `chromium-tamlinux` counts as `chromium`, so Grow does not ask for the stock package and GTK 4. Plan 78 row 32d.
- **2026-12-23** — Command 0.102.2 (patch): on Gentoo, Grow writes `/etc/portage/env/tamlinux-noto` and `/etc/portage/package.env/tamlinux`, so Portage installs Noto without its extra weights and widths. Every script stays in regular and bold, and the files match Void's.
- **2026-12-23** — Command 0.102.1 (patch): Grow's Void check matches Tamlinux's shorter Void package list. It looks for Noto Sans Mono instead of DejaVu Sans Mono, and its hints name `libgbm-devel`, `gcc`, `make` and `binutils` instead of `MesaLib-devel` and `base-devel`. The install help's first Void command does too.
- **2026-12-23** — Command 0.102.0 (minor): `grow/start.sh image build` places a rootstock, grows Tamlinux in it, removes the build account, identity and caches, and packs it with checksums; `image restore` checks them, then erases a named drive, makes the shared boot and Btrfs layout, and sets a new identity (Tamlinux Plan 78 row 29, Gentoo only). `prepare` now shares that code. The Limine menu script rewrites only its own system's marks when `/etc/tam-bud-boot` names one. Gentoo turns off the `gtk` flag of polkit and libpulse and the `gui` flag of wpa_supplicant.
- **2026-12-23** — Command 0.101.0 (minor): `grow/start.sh image` names a drive by path, size and serial and a folder to build in, and shows the drive layout for Arch, Alpine, Void and Gentoo (Tamlinux Plan 78 row 28). It refuses a small, busy or changed drive, a boot partition too full for the kernels, and too little room or user quota. It cannot write yet.
- **2026-12-23** — Command 0.100.0 (minor): `grow/start.sh grow --git-base URL` names one address that holds every repository as `NAME.git`; GitHub stays the default. A clone from an earlier run is pointed at it, a failed fetch now stops Grow, and `libtam` beside `tam-bud` must be at the pinned revision. A clone there on a branch or with changes is not moved.
- **2026-12-23** — Command 0.105.0 (minor): `image build` and `image restore` accept Void (`tam_rootstock/void.lua`). XBPS installs the musl base system into an empty folder, leaving out firmware folders Arch does not install. Grow installs Void's IBus without GTK and the add-on that keeps Chromium's graphics sandbox working on musl.
- **2026-12-23** — Command 0.105.2 (patch): the Alpine apk hook puts the CPU microcode at the front of the initramfs, moves that file to its release name instead of keeping two copies, and removes Alpine's `/boot/boot` link, which the shared FAT partition cannot hold.
- **2026-12-25** — Command 0.111.0 (minor) adds a read-only `image check-boot` for four-system drives before and after an update. Reserve room for another kernel and initramfs as large as the biggest pair present, plus 1 MiB.
- **2026-12-25** — Command 0.110.0 (minor) and corpus 0.189.3 (patch): `image replace` writes one system of a shared drive again from a new image, run from another system there. The new one is built beside the old and takes over its people, passwords, host keys and home folders; then the two change places by renaming. `image undo` puts the old one back from any point, and `image drop-old`, run by the new system, removes it. Partitions, encryption and the other systems are not touched.
- **2026-12-25** — Command 0.109.4 (patch, KB28). For pins with the C tam-macro, Grow checks both keyboard archives before linking consumers and rejects either keyboard program linked to libxkbcommon, including on cache hits.
- **2026-12-25** — Command 0.109.3 (patch): `image restore` and `prepare` mount the new system privately, so that services of a running systemd system do not keep the new drive in use.
- **2026-12-25** — Command 0.109.2 (patch): Grow and image builds go on when the system does not let them change how writes are collected, as in a container without root.
- **2026-12-25** — Command 0.109.1 (patch): growing Tamlinux 0.8.11 or older on Void or Gentoo turns `chronyd` on only if it is installed. 0.108.3 stopped there on Gentoo and left a link to nothing on Void.
- **2026-12-25** — Command 0.109.0 (minor) and corpus 0.189.2 (patch): `image restore --encrypt` and `image send --encrypt` make an 8 GiB boot partition and one LUKS2 partition for all the systems and swap. New images hold `cryptsetup` and start-up files that ask for the passphrase; older images are refused with `--encrypt`. The passphrase travels only through standard input. Without `--encrypt` the drive is laid out as before.
- **2026-12-25** — Command 0.108.3 (patch): grown Void and Gentoo systems start `chronyd`, and the guide prints the command that turns it on unless another time service is on.
- **2026-12-25** — Command 0.108.2 (patch): Alpine images install `tzdata` and start BusyBox `ntpd`, and the guide prints the command that turns `ntpd` on.
- **2026-12-25** — Command 0.108.1 (patch): opening a page no longer reads the search index, which took 22 of its 26 ms; the first search reads it. Corpus checks lint pages on every processor. `make test` runs its parts side by side.
- **2026-12-25** — Command 0.108.0 (minor) and corpus 0.189.1 (patch): on the live system `tam grow rollback`, `resume` and `uninstall` now only say what they would do until they get `--apply`. Every action but `guide` refuses `--dry-run`, which they used to ignore. A test script had removed a running installation with `uninstall --root / --dry-run`. The `transaction` forms in the install and undo scripts are unchanged.
- **2026-12-25** — Command 0.107.1 (patch): Grow builds `tam-last` with `ATOM_PREFIX`, because `tam-last` 0.3.27 takes its window code from `tam-atom`. A new `tam-atom` pin now rebuilds `tam-last` too. Older `tam-last` pins ignore the option.
- **2026-12-23** — Command 0.106.3 (patch): the install help says how to preview `image restore`, what each stop means and how to recover. It says there is no network route yet.
- **2026-12-23** — Command 0.107.0 and corpus 0.189.0 (minor): `image send` copies images to another computer over SSH and restores them there, so a stopped copy changes no drive. Restore compares each system it reads back with its image. The write no longer needs `wipefs` or a `resolv.conf`, and the Alpine image carries `sfdisk` and `blkid`, which an installed Alpine lacked.
- **2026-12-23** — Command 0.106.2 (patch): the Void kernel hook passed an empty kernel name to the menu script, which updated the menu and then failed.
- **2026-12-23** — Command 0.106.1 (patch): every `--image` stopped with a Lua error in 0.106.0. A test now runs the command line.
- **2026-12-23** — Command 0.106.0 (minor): `image restore` takes one `--image` for each rootstock, erases the drive once and fills a subvolume for each. All images must come from one Tamlinux commit.
- **2026-12-23** — Command 0.105.3 (patch): the Void image asks XBPS for `iputils`, so it has `ping`. Nothing else in the base list brought it.
- **2026-12-23** — Command 0.105.1 (patch): `image restore` mounts the boot partition as `vfat` by name. A minimal BusyBox system refuses the untyped mount before the module is loaded.
- **2026-12-25** — Command 0.111.1 (patch): a chosen mirror was used for packages only on Gentoo. On Arch, Alpine and Void it now replaces the system's own repository file for each package command, in a private mount, so settings and signature checks stay. XBPS checks no signatures in a folder, so Void takes only an HTTP address. XBPS also refreshes its package list first.
- **2026-12-26** — Command 0.112.0 (minor) adds `tam-image-update` on drives written by image restore. It uses the native package manager and Grow, saves the system and its boot files before changing them, and checks all Limine entries and the available boot space before and after the update. It can restore the saved system from another rootstock on the drive.
- **2026-12-26** — Command 0.112.1 (patch): `tam grow` and `tam rollback` run while an update is interrupted; every other command still refuses and names them. Grow flushes a cached build, stage or new clone to the disk before giving it its final name, because a later grow trusts the name. Git fetches use `core.fsync=all`. A damaged clone is named, never deleted.
- **2026-12-26** — Command 0.113.0 (minor): Grow builds `tam-balm` when `components.lock` pins it. It is optional like `tam-moon`, so cultivars from before it still grow. It needs no new package: `tam-pane` already brings `libinput`.
- **2026-12-26** — Command 0.113.2 (patch): `source-build.json` names `tam-alot` `4ee195e`, the revision recorded for Tamlinux 0.8.12.
- **2026-12-26** — Command 0.113.1 (patch): `/etc/profile.d/tamlinux.sh` prepends `$HOME/.local/bin` to `PATH` when the directory exists and is not already listed, so local development builds take precedence in login shells on every rootstock (including Alpine's `ash`).
- **2026-12-26** — Command 0.114.0 (minor): `tam-image-update` reads `/etc/tamlinux/mirrors` (`files=` and `git=`) and then uses only those. With a chosen mirror or Git server it checks that both answer before saving or changing anything. Without the file it behaves as before, so no private address is in the product.
- **2026-12-26** — Command 0.114.1 (patch): `tam-image-update --scion` grew with the image's own `tam-bud`, which scion updates never replaced, so it could not build a newer cultivar. It now runs the grow command of the `tam-bud` the cultivar pins, then copies that into `/opt/tam-bud` unless the installed one is newer.
- **2026-12-26** — Command 0.114.2 (patch): util-linux `agetty` printed the welcome twice on Void and Gentoo, from `/etc/issue` and `/usr/lib/issue.d`. Grow now writes an empty `/etc/issue.d/70-tamlinux.issue`, which hides the second, and removes it on uninstall.
- **2026-12-26** — Command 0.114.3 (patch): a new Arch image did not enable `systemd-resolved`, while `/etc/resolv.conf` pointed at it, so no name resolved. The image now enables it.
- **2026-12-26** — Command 0.115.0 (minor): `image restore`, `image send` and `prepare` set the new system's time zone, from `--timezone` or from the computer doing the install. `image replace` keeps the old system's zone, and `grow` on an installed system leaves it alone.
- **2026-12-27** — Command 0.115.1 (patch): a new install and the guided Grow name the cultivar Newport Beauty, the name for 0.9.
- **2026-12-27** — Command 0.115.2 (patch): source-build.json names the tam-alot revision of Guide 0.190.0, so Grow accepts it.
- **2026-12-27** — Command 0.116.0 (minor): `tam-image-update` works on a drive that holds one system, and `--undo NAME --drive /dev/NAME --size BYTES --serial TEXT` puts the saved system back from a system started on USB, asking for the passphrase of an encrypted drive.
- **2026-12-27** — Command 0.117.0 (minor): Grow builds and installs `tam-lets`, the dock's applets, when `components.lock` pins it. The pin is optional, so older versions still grow.
- **2026-12-27** — Command 0.118.0 (minor): Grow builds the components that need only tam-moon, libtam and tam-atom together under one job limit, and hashes staged files with `sha256sum` in batches. A fresh build takes about 39 s instead of 61 s on a 16-CPU host, and a cached one 2 s instead of 9 s.
- **2026-12-28** — Command 0.119.0 (minor): Grow builds and installs `tam-glot` and `tam-taos` when `components.lock` pins them, and Gentoo builds Poppler with its cairo flag. Both pins are optional, so older versions still grow.
- **2026-12-28** — Command 0.119.1 (patch): source-build.json names the tam-alot revision of Guide 0.191.1, so Grow accepts it.

- **2026-12-28** — Command 0.120.0 (minor) adds staged size comparisons, smaller Arch builds and prerequisite checks.
- **2026-12-28** — Command 0.121.0 (minor) wires the `tam-balm` default console login hook into Grow's shared `/etc/profile.d/tamlinux.sh` across all four rootstocks.
- **2026-12-28** — Command 0.121.1 (patch) drops `grim` and `slurp` from Grow's Arch packages and preflight; `tam-twig` 0.4.80 replaces them.
- **2026-12-28:** Command 0.121.2 (patch): Grow accepts the `tam-alot` revision `c003a47` that Tamlinux 0.9.3 pins.
- **2026-12-28:** Command 0.121.3 (patch): on Gentoo, Grow sets `net-mail/isync sasl` and compiles `isync` once, also where an earlier Tamlinux installed Gentoo's own build without it.
- **2026-12-28:** Command 0.122.0 (minor): Grow writes `share/tamlinux/components.json` beside `version-notes.txt`, from the locked components and the notes since 0.8.10, and `tam grow verify` checks it. The dock shows it.
- **2026-12-31:** Command 0.127.0 (minor): partition `Makefile` `SRC` into `HELP_SRC`, `GO_SRC`, `GROW_SRC`, and `WIPE_SRC` so `tam` and `tam-test` link `HELP_SRC` only (excluding `src/upgrade.c`, removing all six leftover `tam_cmd_*` symbols from `build/tam`), remove unused `upgrade.h` and `install.h` includes from `src/corpus.c` and `src/views.c`, and keep `tam_install_guard("tam")` active on read-only help commands (NB38, Q3).
- **2026-12-31:** Command 0.126.0 (minor): split `tam-go` (`go`, `start`, `run`) into a standalone binary linking `libtam` only (NB37), move `tam_cmd_run()` into `src/run_cmd.c` and extract lightweight `info`/`tldr` root and availability helpers into `src/doc_avail.c` (no `render.h`, `tldr.h`, `archwiki.h`, or `html_scan.h` dependency), forward `go`/`start`/`run` from `tam` via sibling `execv()`, complete the four-binary `/usr/bin/{tam,tam-go,tam-grow,tam-wipe}` layout in `install-bud` (Q1), `transaction.lua`, `chop.lua`, and `tam_cmd_uninstall --self`.
- **2026-12-31:** Command 0.125.0 (minor): split `tam-grow` and `tam-wipe` into standalone binaries linking `libtam` only (NB36), move `tam_find_knowledge_root()` into `src/identity.c` and `cmd_where()` into `src/where.c`, forward matching `tam` subcommands via sibling `execv()`, install `/usr/bin/{tam,tam-grow,tam-wipe}` in `install-bud` (Q1), symlink them unconditionally in `grow/lua/tam_grow/transaction.lua`, and preserve/remove them in `chop.lua`.
- **2026-12-31:** Command 0.124.8 (patch): accept `tam-alot` `f95a1347aaf7` in `source-build.json` for Tamlinux 0.9.5.
- **2026-12-30** Command 0.124.7 (patch) identifies tam-pane as a tiling Wayland compositor in the installed component list.
- **2026-12-30:** Command 0.124.6 (patch): Grow builds `tam-edit`, `tam-view` and `tam-file` with `tam-atom` and installs their desktop entries (W164).
- **2026-12-30:** Command 0.124.5 (patch): Use `lua5.5` across `tam-bud` `Makefile`, Grow (`main.lua`, `serve.lua`, `session.lua`, `layout.lua`, `preflight.lua`), scripts, and tests; `grow/start.sh` installs `lua5.5`/`lua55` first and falls back to `lua5.4`/`lua54` on older live systems.
- **2026-12-30:** Command 0.124.4 (patch): Grow `layout.lua` rewrites `#!/usr/bin/env lua5.5` and bare `lua5.5` in staged shell scripts to `/usr/bin/lua5.5`, and `session.lua` `apply_defaults` dispatches `#!/usr/bin/env lua5.5`.
- **2026-12-29:** Command 0.124.3 (patch): Fix B8 — Grow checks `/proc/<pid>/exe` for running desktop processes and versions, keeps any running version during prune, allows install and rollback while the desktop runs with a restart note, and refuses uninstall/chop even when the desktop was started from a text console (W163).
- **2026-12-29:** Command 0.124.2 (patch): Grow accepts the `tam-alot` revision of Guide 0.191.3. Corpus 0.190.1: the rootstock entry names all four, with Alpine preferred (W162).
- **2026-12-29:** Command 0.124.1 (patch): the session file of a new install loads the settings from `~/.local` when they are there (W161).
- **2026-12-29:** Command 0.124.0 (minor): a program in `~/.local/bin` comes before the packaged one in logins, services and `tam run` (W161).
- **2026-12-29:** Command 0.123.0 (minor): Grow installs `NotoEmoji-Regular.ttf` from `tam-stem` 0.3.36 in `/usr/share/fonts/tamlinux` beside the icon font, so terminals draw emoji on every rootstock.
- **2026-12-31:** Command 0.128.0 adds the native User Guide to full desktop
  builds. The graphical reader and text pager load the same pages and use
  the same Guide search and navigation. Corpus 0.190.2 updates the
  instructions on the Welcome and index pages for both interfaces.
- **2026-12-31:** Command 0.129.0 redesigns the desktop Guide with responsive navigation, separate page find and a reading level selector. Desktop builds require tam-atom 0.6.39.
- **2026-12-31:** Command 0.129.1 (patch): the desktop Guide window title and in-window header subject read `Tamlinux User Guide - <page title>` (plain `Tamlinux User Guide` for untitled pages and the guide home page).
- **2027-01-01:** Command 0.129.2 (patch): handle `Ctrl+G` (`0x07`) alongside `g` in the terminal pager and inside sandbox prompts (NB40). Corpus 0.191.0 (minor): add offline program Guide hub and 20 reference pages under `knowledge/help/programs/` for every Tamlinux 0.9 ship and preview program (NB40).
- **2027-01-01:** Command 0.129.3 (patch): answer `g` and `Meta+G` in the desktop User Guide window (NB40).
- **2027-01-01:** Command 0.129.4 (patch): Grow builds `tam-dump` with `atom = true` and `desktop = true` for its window (NB89).

- **2027-01-01:** Command 0.130.0 gives the graphical Guide a dedicated reading-level row, section labels, a combined sidebar, and an optional two-column reader. Desktop builds require tam-atom 0.6.42.
- **2027-01-01:** Command 0.130.1 moves the graphical Guide breadcrumb into the header, with a sidebar chevron, a direct reading-level menu, and one- and two-column buttons.
- **2027-01-01:** Command 0.131.0 restyles the graphical Guide (Contents button, breadcrumb links, segmented column control from 1280 wide, sidebar surface, article typography). Needs tam-atom 0.6.43.
- **2027-01-01:** Command 0.132.0 shows two-column tables as term lists in the graphical Guide and starts wide windows with two columns; the reading level stays a dropdown. Needs libtam 0.65.0.
