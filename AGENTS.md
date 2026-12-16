# Working on tam with an AI agent

Read this before changing anything in this repository. It applies to every
agent (Claude Code, Codex, Antigravity, OpenCode or another). The developer
directs the work. The custom delegation system was retired on 2026-10-16;
delegation through skills supplied by OpenAI or another trusted source is
allowed within the developer's task (clarified 2026-10-17). All agents follow
the same path-claim rules; old briefs do not assign work or override them.

## Start here

- `ROADMAP.md`, section 3 ("Current state and follow-up"): what each branch
  carries and what is still pending. Section 4 lists deferred ideas; none is
  scheduled.
- `docs/plans/development.md`: ownership, lanes, versioning and the decision
  record. Read the section you need, not the whole file.
- A milestone's own plan in `docs/plans/`, when the roadmap links one.
- `docs/plans/README`: every plan's current status and replacement/evidence.
- Before creating, revising or closing a plan, follow `docs/plan-maintenance.md`.
  Update the plan index, roadmap and current development contract together.
  Read a closed plan as history; its old task list assigns no new work.

The knowledge system (command 0.30.0 / corpus 0.31.0), source upgrades and
stage switching (`docs/plans/upgrade.md`, command 0.31.0 / corpus 0.32.0),
reliable corpus builds (corpus 0.32.2), the
[developer loop](docs/plans/dev-loop.md) (TCK11–TCK14), and
[pager quick keys](docs/plans/pager-quick-keys.md) (TCK15–TCK19, command 0.34.0 /
corpus 0.35.1) are complete. Await the developer's direction for the next
approved outcome; nothing else is approved. Allocate versions from current
files when implementing. Do not revive the former seven-part contents,
three-track model or withdrawn parser/installer version reservations.

The developer approved the [subject-library reorganization](docs/plans/subject-library.md).
Its subject hierarchy replaces the five-part organization; the one-page learning
levels and dynamic path contracts remain.

Discuss a design choice with the developer before you build it. A version
number in a request is data, not permission to release anything.

## Share the clone; claim what you edit

Several agents work in this one checkout at the same time. Do not create a
Git worktree or a copy of the repository. Before editing, claim exactly the
paths you will change with `tam-work`, run inside this clone:

```sh
export TAM_WORK_OWNER=<your tool, e.g. agy> TAM_WORK_SESSION=<your conversation id>
tam-work begin --scope src/pager.c --scope tests/run.sh --note 'what and why'
```

Set the owner and session once per conversation; without them `tam-work`
refuses to start. Run `begin` again to add paths. Commit only your paths
(`git commit -m '...' -- <paths>`); never `git add -A`, `git add .` or
`git commit -a`. Never switch branches, stash, reset, rebase or amend in this
shared checkout. Finish with `tam-work finish --note 'outcome'` once the
work is committed, or when it is cancelled.

## Lanes

| Lane | Paths | Build | Tests |
| --- | --- | --- | --- |
| Command | `src/`, `bin/`, `completions/`, `man/`, `tests/render/`, `tests/render.sh` | `make command` | `make test-command` |
| Corpus | `knowledge/`, `tools/`, `tests/test_lint_corpus.lua`, `tests/test_build_index.lua` | `make corpus` | `make corpus-and-test` |
| Shared | `Makefile`, `tests/run.lua`, `tests/guide.lua`, `ROADMAP.md`, `README`, `AI-BLAME.md`, `docs/plans/` | | `make test` |

Two agents can work at once if each claims one lane. Claim both lanes for a
change that couples them, such as new renderer support and the pages that
use it. Shared files move by handoff: claim one only while you edit it. A
new file such as your own `work/` record conflicts with nobody; `work/WHATNOW`
is shared, so claim it while you revise it.

A corpus-only release stays inside the corpus lane: new pages are discovered by
`tests/guide.lua`, and the expected corpus version is read from
`knowledge/version`.
Command tests must not depend on what the pages say. Interactive pager tests in
`tests/run.lua` read `tests/fixtures/` (the small guide in `tests/fixtures/guide/`
stands in for the corpus), never `knowledge/`; `make check-repo` enforces this,
and a deliberate exception needs a `-- live-corpus: <reason>` comment on the line
before it. Live-corpus checks belong in `tests/guide.lua` and must not depend on
link order or wording.
The corpus 0.31.0 knowledge-system plan also needs command support; claim the
affected paths in both lanes for those slices and keep the versions independent.

Before you write or change a corpus page, read `../tam-alot/docs/corpus-authoring.md`:
the sourcing rule, where each kind of fact lives, the public boundary and the
steps for adding a page. Corpus audits follow `../tam-alot/docs/corpus-audit.md`.

## Versions

- **Command:** `TAM_COMMAND_VERSION` in `src/version.h`, the same number in
  the top-level `VERSION`, the matching
  `--version` assertion in `tests/run.lua`, a line in the decision record of
  `docs/plans/development.md`, and in `ROADMAP.md`: the
  `**Current Command Version:**` header, the `dev` row in section 3, and a
  `| **<version> command** | ... |` row in section 2 (`Delivered history`).
- **Corpus:** `knowledge/version`, and in `ROADMAP.md`: the
  `**Current Corpus Version:**` header, the `dev` row in section 3, and a
  `| **<version> corpus** | ... |` row in section 2 (`Delivered history`).
- New capability or new pages take the minor bump; fixes and corrections
  take the patch bump. Bump in the same change that adds the feature, update
  every place above in the same commit, and run `make check-repo` before
  committing. `.githooks/pre-push` (enabled with
  `git config core.hooksPath .githooks`) runs `tools/check-repo.lua` before
  every push.

## Build, test and install

- `make dev` is the developer's loop; agents do not run it.
- `make test` runs both suites. Renderer goldens are small fixture pages in
  `tests/render/`; after an intended rendering change, refresh them with
  `UPDATE=1 tests/render.sh build/tam` and read the diff before committing.
  Corpus pages have no snapshots.
- `make corpus` hashes inputs and reuses unchanged page summaries, preserving
  unchanged outputs. `make corpus-check` is the fast editing check, and
  `make preview PAGE=…` opens a source page with an existing reader.
  `CORPUS_CACHE=0` bypasses cached successes. `make corpus-and-test` rebuilds first, then runs the corpus checks.
  After committing pages, rerun `make corpus` and commit any changed indexes:
  the index records each page's commit history, so it is one commit behind
  until that follow-up commit.
- `make install` honors `PREFIX` (defaulting to `~/.local` for dev builds;
  pass `PREFIX=/usr` for a package/system build), auto-detects `../tam-alot`
  when present, and allows uncommitted working trees (`--version` appends
  `-dirty` for uncommitted command sources). `make install-full` and
  `make install-corpus` enforce `check-clean-tree` and refuse while any
  command or corpus path is uncommitted, naming the index follow-up commit
  when that is all that is missing. `make install-bud` stages the static
  bare-rootstock bootstrap payload under `$(DESTDIR)/usr`.
- The live `tam ask` checks need a local Ollama server with the models named
  in `tests/run.sh`; without one they are skipped with a note.
- Run builds and tests in the foreground with a time limit. Do not wait on
  background tasks, and do not search large system trees such as
  `/usr/share/doc` recursively; both have stalled earlier sessions.
- Do not install a build as a side effect of planning or content changes.
  Test/Run delivery uses a recorded `tamlinux-packages` assembly on the
  developer's exact-candidate instruction. Any explicitly requested development
  install follows the component-development runbook, uses the development
  prefix, and records/removes that override as the runbook requires. It is not
  packaged acceptance. The installed command reads its installed corpus;
  source verification must explicitly select the checkout corpus.

## Branches

Work on `dev`; push only `dev` (check `git log @{u}..` for other
agents' commits first). `test`, `main`, tags and GitHub releases move only
on the developer's explicit Test, Run or Release instruction.

## Provenance

Follow `work/README-work`. Start by reading `work/WHATNOW`: what was just
done and what comes next. Every AI-assisted commit carries
`Co-authored-by`, `AI-Tool: <tool> <version>` and `AI-Model: <model-id>`,
with the tool version checked from the running binary, not remembered.
Each session writes one plain-text record, `work/W<number>-<name>`, quoting
the developer's prompts verbatim, and revises `work/WHATNOW` as a whole;
both go in a commit with the work. The records from before 2026-11-17 in
`work/history/` and the session table in
`AI-BLAME.md` are history: add nothing to them.

Public files never contain conversation or session IDs, transcript or
store paths, home-directory paths, or the names of private repositories.
Before pushing, search your diff for them; a shortened ID can only be
caught by reading.
