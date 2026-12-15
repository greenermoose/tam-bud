# Refactor plan: split `tools/dev.lua` into maintainable modules

**Status:** Done. `tools/dev.lua` is 130 lines and the twelve modules are in
`tools/dev/`. The optional phase 2 at the end has not been requested. The
text below describes the file before the split.

Basis: `dev.lua`, 1,712 lines, SHA-256 beginning `e868bf39a732`.
This is the current tam-bud version: corpus (`knowledge/`) and command (`src/`)
lanes, ten workflow steps, `--root` fixture support, and a public `M` table
returned when the file is required instead of executed.

## Goal

Make each part easy to find, read, test, and change without scrolling a
1,712-line file, while changing no behaviour during the split.

Target shape:

- `tools/dev.lua` becomes a thin facade: bootstrap, CLI parsing, help text,
  and compatibility re-exports. About 100-130 lines.
- Twelve focused modules under `tools/dev/`, each roughly 60-260 lines.
- One-way dependencies. No module requires the facade.
- The existing public `M` API keeps working until callers and tests have
  deliberately migrated.

Non-goals for this refactor:

- No behaviour fixes, prompt wording changes, or workflow reordering.
- No signature changes to the step functions.
- No new framework, class system, or dependency-injection layer.
- No renaming of make targets, claim scopes, version files, or messages.

If a bug is noticed while moving code, note it and fix it in a separate
commit after the extraction that exposed it.

## What the file looks like now

The ten step headings help, but about 710 lines before step 1 are shared
infrastructure: constants, errors and timers, string/path helpers, FFI
streaming process execution, git/make wrappers, working-tree scanning, staged
text editing, and ROADMAP history-row insertion. The public `M` table mixes
all of it together: 44 `M.` functions, 13 public data fields, mutable timers,
step functions, and `main`.

Three couplings decide whether the split stays clean:

1. **Timers and prompts.** `M.WORK_SECONDS`, `M.NETWORK_SECONDS`, and
   `M.PROMPT_SECONDS` are mutated by `read_answer`, `run_git`, and `run_make`,
   and reset by `main`. They need one owner.
2. **`script_dir`.** The facade uses it to extend `package.path`, and `main`
   uses it to find the default repo root. Moving `main` must not change what
   either resolves to.
3. **Possible monkey-patching.** If tests replace fields such as `M.run_git`
   or `M.read_answer` to stub behaviour, internal calls through module tables
   would bypass those stubs. This must be checked before extraction begins
   (commit 0 below).

## Target layout

```text
tools/
  dev.lua                 facade: bootstrap, CLI, help, M re-exports
  dev/
    util.lua              text, path, and list helpers
    context.lua           DevError, timers, prompt reading
    exec.lua              streaming runner, git and make wrappers
    repo.lua              generated/index paths, repo map, tree scan
    claim.lua             tam-work claim acquire/release
    edit.lua              staged text edits, ROADMAP history rows
    collect.lua           step 3: present changes, diff/quit prompt
    version_files.lua     read/apply corpus and command version edits
    versions.lua          step 4: decide and apply version bumps
    build.lua             step 5: build/test choice and failure explanation
    publish.lua           steps 6-10: commit, index, install, push, finish
    workflow.lua          step 1 preflight and main orchestration
```

Why this grouping:

- Foundation modules (`util`, `context`, `exec`) know nothing about the
  workflow.
- Domain modules (`repo`, `claim`, `edit`, `version_files`) own one external
  concern each: the working tree, `tam-work`, staged file edits, and version
  file formats.
- Step modules (`collect`, `versions`, `build`, `publish`, `workflow`) read
  in workflow order and contain the prompts and printing for their steps.
- Constants live with their owner instead of in one grab-bag: generated and
  index paths in `repo.lua`, page-check data in `build.lua`, history regexes
  in `edit.lua`. The facade re-exports them for compatibility.
- `prompt_coverage_gap_check` and `prompt_unit_tests` move from the versions
  section to `build.lua`, where they are used.
- Small modules (`context`, `claim`) are deliberate: each owns a lifecycle or
  shared state that would otherwise become a hidden coupling.

## Module map

Line ranges refer to the uploaded file. Estimated sizes include a short
header comment, local requires, and the return table. Total code will grow
somewhat (roughly 1,850-1,950 lines across all files); the win is
navigability and testability, not fewer lines.

| Module | Moves from lines | Est. size | Owns | May require |
|---|---|---:|---|---|
| `util.lua` | 87-188, 375-380 | ~130 | `trim`, `rstrip_slash`, `split_lines`, `split_nul`, `expanduser`, `resolve_path`, `which`, `is_list_member`, `path_is_under` | `posix` |
| `context.lua` | 66-85, 301-311 | ~60 | `DevError`, `dev_error`, `is_dev_error`, timer state and reset, `read_answer` | `posix` |
| `exec.lua` | 190-299, 313-360 | ~180 | FFI streaming runner, `clean_make_env`, `run_git`, `run_make` | `util`, `context`, `ffi`, `bit`, `posix`, `proc` |
| `repo.lua` | 32-64, 362-373, 382-547 | ~240 | `GENERATED_EXACT`, `INDEX_PATHS`, `CATEGORIES`, `is_generated_path`, `scope_covers_path`, `load_repo_map`, `categorize_path`, `scan_working_tree` | `util`, `context`, `exec`, `posix`, `proc`, `json` |
| `claim.lua` | 759-798 | ~60 | `step_claim`, `release_claim`, `TAM_WORK_*` environment setting | `util`, `context`, `posix`, `proc` |
| `edit.lua` | 549-710 | ~185 | `staged_text`, `replace_once`, `write_staged`, history-row regexes, `history_row_present`, `insert_history_row` | `context`, `posix`, `re` |
| `collect.lua` | 804-919 | ~140 | `step_collect_changes`, change presentation, diff pager prompt | `util`, `context`, `exec`, `repo`, `proc` |
| `version_files.lua` | 924-998, 1025-1103 | ~180 | semver parse/next, corpus/command version readers, summary recovery, bump prompt, `apply_corpus_version_edits`, `apply_command_version_edits` | `util`, `context`, `exec`, `edit`, `posix`, `re` |
| `versions.lua` | 1105-1248 | ~170 | `step_versions` | `util`, `context`, `claim`, `edit`, `version_files`, `posix` |
| `build.lua` | 999-1023, 1254-1373 | ~170 | `PAGE_CHECKS`, recipe regexes, `PAGE_ONLY_OTHER`, `failing_check`, `is_corpus_only_change`, `explain_test_failure`, coverage/unit-test prompts, `step_build_and_test` | `util`, `context`, `exec` |
| `publish.lua` | 1379-1439, 1445-1492, 1498-1562, 1568-1587, 1593-1624 | ~255 | `build_default_subject`, `step_commit`, `step_index_followup`, `step_install`, `step_push`, `step_finish`, `format_commit_status` | `util`, `context`, `exec`, `repo`, `claim`, `build`, `posix`, `proc` |
| `workflow.lua` | 715-753, 1626-1684 | ~125 | `step_preflight`, `main` orchestration, timing report, claim cleanup | `util`, `context`, `exec`, `repo`, `claim`, `collect`, `versions`, `build`, `publish`, `posix` |
| `dev.lua` facade | 1-30, 1686-1712, plus re-exports | ~100-130 | `script_dir`/`package.path` bootstrap, CLI parse, help, exit codes, explicit `M` re-export list | all `dev.*`, `cli` |

Dependency rules:

- Arrows point one way only, roughly facade -> workflow -> steps -> domain ->
  foundation. `publish` may use `build.is_corpus_only_change`; `build` must
  not use `publish`.
- No module requires `dev.lua` or reads the facade's `M` table. That is what
  prevents require cycles.
- Modules use the house style already agreed for Tamlinux Lua: local
  requires, local helpers, one returned table, no globals, no `module()`.
- Requiring a module has no side effects beyond defining tables and compiling
  its regexes. Only the facade runs CLI code, and only when executed as a
  script, exactly as now.
- Each module starts with a two-to-four-line header: what it owns, what it
  may require, and any data contract it relies on.

## Compatibility facade

`tools/dev.lua` keeps returning `M` with the same 57 public fields: the 44
functions, `DevError`, the three timers, and the nine constant/regex fields.
Re-export explicitly, one line per field, grouped by owning module. The list
doubles as documentation and as a checklist; do not copy fields with a loop.

Two details need care:

- **Timers.** `context.lua` owns the timer state. The facade exposes
  `M.WORK_SECONDS`, `M.NETWORK_SECONDS`, and `M.PROMPT_SECONDS` through a
  metatable `__index`/`__newindex` proxy to that state, so existing reads,
  writes, and resets keep working while `exec` and `read_answer` update the
  single owner. Note that `pairs(M)` may not list proxied keys; the API
  inventory check must test the explicit field list, not only `pairs`.
- **`main` and `script_dir`.** The facade computes `script_dir`, extends
  `package.path` (the existing `lib/?.lua` and `?.lua` entries make
  `require("dev.workflow")` resolve to `tools/dev/workflow.lua`), then calls
  `workflow.main(root, dry_run, script_dir)`. The facade's `M.main(root,
  dry_run)` wrapper supplies `script_dir`, preserving the public signature
  and the default-root behaviour, including for relative or symlinked
  invocation paths. Do not "fix" path resolution during the split.

Constant tables are re-exported by reference, so existing code that mutates
`M.INDEX_PATHS` contents still affects the owner module. Reassigning
`M.INDEX_PATHS = {...}` would not; commit 0 checks whether anything does
that.

## Data contracts to write down

Add short contract comments where each table is created or first consumed.
These already exist implicitly; the refactor is the moment to state them:

- `changes`: `{ paths, untracked = { [path] = true }, corpus, command,
  other, excluded = { { path, claim_row }, ... } }`. `step_versions` appends
  edited version files to `paths` and the matching lane list.
- `claim_state`: `{ owner, session, active }`; `release_claim` is idempotent
  and safe to call from cleanup paths.
- `version_info`: `{ corpus_version, command_version, summary }`, fields nil
  when that lane did not change.
- `committed`: list of `{ short_sha, subject }` pairs, appended by commit and
  index steps, read by finish and error reporting.
- `texts`: staged-edit map from absolute path to pending file content;
  nothing reaches disk until `write_staged`.
- Process results: `{ code, returncode, stdout, stderr }` from `run_git`,
  `run_make`, and the streaming runner (streaming merges stderr into stdout
  and sets `stderr = nil`; preserve that).

## Migration sequence

Work on the `dev` branch, one extraction per commit, in dependency order.
Each commit must leave the tool working. The technique that keeps diffs
reviewable: when a function moves, delete its definition from `dev.lua` and
leave an alias (`M.run_git = exec.run_git`, `local trim = util.trim`), so
remaining call sites do not change in that commit. Inside the moved code,
change only the references it makes (`M.dev_error` -> `context.dev_error`,
`M.run_git` -> `exec.run_git`, timers -> `context` state). Keep signatures,
strings, ordering, and error messages identical.

0. **Baseline, no code movement.** Inventory callers and tests: search for
   code that loads `dev.lua` and for assignments to `M.` fields
   (monkey-patching, timer writes, constant reassignment). Record the public
   field list with types. Capture `--help` output and a `--dry-run` run
   against a fixture repo (below). Note which existing test targets cover
   this file. If tests stub `M.` fields, stop and decide: update the tests to
   stub module tables, or introduce an explicit context object first. Do not
   discover this halfway through.
1. **`util.lua`.** Move text/path/list helpers; alias the locals in
   `dev.lua`. Pure functions, easiest first proof of the pattern.
2. **`context.lua`.** Move `DevError`, timers, and `read_answer`; add the
   facade timer proxy. Verify prompt timing still accumulates.
3. **`exec.lua`.** Move the FFI streaming runner and git/make wrappers.
   Preserve buffer lifetime handling (`keep` table), wait-status decoding,
   environment cleaning, and network/work timer attribution.
4. **`repo.lua`.** Move path constants, categorisation, and
   `scan_working_tree`, including rename/copy handling and claim exclusion.
5. **`claim.lua`.** Move claim acquire/release. Preserve environment
   setting, the no-paths early return, and idempotent release.
6. **`edit.lua`.** Move staged edits and history rows. Preserve the
   exactly-once checks and the "no version file was changed" errors.
7. **`collect.lua`.** Move step 3 unchanged, including warnings, diff-stat,
   untracked listing, and the pager.
8. **`version_files.lua`.** Move version readers and both apply-edits
   functions. These are the most fixture-testable parts; test them on temp
   copies before and after.
9. **`versions.lua`.** Move `step_versions`. Preserve claim-before-edit
   ordering for each lane and the missing-history-row repair.
10. **`build.lua`.** Move step 5 plus the coverage/unit-test prompts and
    failure explanation.
11. **`publish.lua`.** Move steps 6-10 helpers: commit, index follow-up,
    install, push, finish. Preserve install prefix guards and the
    `type -a tam` verification exactly.
12. **`workflow.lua` and facade finish.** Move preflight and `main`; slim
    `dev.lua` to bootstrap, CLI, help, and the explicit re-export list. Add
    the module map as a comment in the facade header. Final API and
    dependency audit.

## Validation

After every extraction commit:

- Syntax-check every Lua file (for example `luajit -bl` or `loadfile` in a
  loop, or the repo's existing lint target if there is one).
- Run the globals-leak check if available; no module may add globals.
- Diff the public `M` field list against the commit-0 inventory.
- Run the targeted tests for the moved module, plus `--help`.
- Run `--dry-run` against the fixture repo and compare output with the
  baseline, ignoring the timing line.

Fixture repo for safe end-to-end checks: a temp git repo on branch `dev`
with `knowledge/version`, `src/version.h`, `ROADMAP.md`, `tests/run.sh`,
`docs/repo-map.md`, and a Makefile whose targets (`test`, `corpus-check`,
`corpus`, `corpus-identity`, `check-repo`, `corpus-tool-tests`, `command`,
`install-corpus`, `install-full`) record their arguments and succeed. Put a
fake `tam-work` first on `PATH` that answers `status --json`, `begin`, and
`finish`. That exercises scan, claim, collect, versions, build choice,
commit, index, install guards, and finish without touching the real repo,
real claims, or a real push. Interactive steps need a pty or scripted stdin
where preflight's terminal check applies; dry-run does not.

Characterisation tests worth having before the relevant extraction, if they
do not already exist:

- `util`: split/trim edge cases, `resolve_path` with a non-existent tail,
  `which` with and without a slash.
- `repo`: generated paths, scope coverage (`tam-bud`, `tam-bud/...`, plain
  prefixes), longest-match categorisation, scan with rename, untracked, and
  other-session claim exclusion.
- `edit`: `replace_once` zero/one/two matches, regex backreferences,
  history-row insertion and already-present detection.
- `version_files`: semver parse/next, command version from text, corpus and
  command apply-edits on fixture copies, including the shared ROADMAP row.
- `build`: `is_corpus_only_change` lanes, `failing_check`, and the three
  `explain_test_failure` branches.
- `publish`: default subject with neither/one/both versions,
  `format_commit_status` empty and non-empty.

Final acceptance:

- `tools/dev.lua` is 130 lines or fewer; no module exceeds about 260 lines.
- Public `M` fields match the baseline list exactly.
- `--help` output is byte-identical; fixture `--dry-run` output matches the
  baseline apart from timing.
- Existing test targets pass; a scratch-clone interactive run with the fake
  `tam-work` and a throwaway install prefix completes all ten steps.
- Require graph matches the module map: no cycles, no facade requires.
- A reader can answer "where do I change X?" from the facade header alone.

Rollback is per-commit: revert the single extraction commit. Do not push
until the final validation passes, so `dev` never carries a half-split tool
to other machines.

## Risks and open checks

- **Monkey-patching** (commit 0) is the main unknown. Facade re-exports keep
  the API, but internal module-to-module calls bypass stubs placed on `M`.
- **Timer proxy** is the one piece of new mechanism. Keep it tiny and
  covered by the API inventory check.
- **`script_dir` resolution** must be byte-for-byte behaviour-preserving,
  including relative invocation and `--root` fixtures.
- **FFI streaming** code must move verbatim; buffer lifetime and EINTR
  handling are easy to break with innocent-looking cleanups.
- **Claim safety**: extraction must not reorder scan, claim, collect, and
  version-edit claiming. The dry-run path must still take no claim.

## Optional phase 2, after the split settles

Only if a concrete need appears:

- Replace the timer singleton and direct `print`/`read_answer` calls with an
  explicit context object passed to steps, for isolated tests.
- Migrate callers from facade `M.` fields to the owning modules, then delete
  re-exports that nothing uses.
- Split `publish.lua` into `commit.lua` and `install.lua` if it grows past
  the size budget.
- Add type annotations (EmmyLua-style comments) for the data contracts.

None of these should block or complicate the mechanical split.
