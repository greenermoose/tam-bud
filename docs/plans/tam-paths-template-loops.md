# Tam Guide templates: list loops and a compact Learning Paths index

**Plan status:** Completed
**Reviewed:** 2026-12-14
**Scope:** Command 0.85.0 (`tam-bud` only; no corpus change).
**Authority:** Developer-supplied plan and copy-paste prompt, 2026-12-14;
approved with "go" the same day. Extends the template engine from
W49 (command 0.81.0).
**Next action:** None. Follow-ups below are developer-directed only.

## Problem and agreed outcome

The template engine supported only `{{ name }}`, `{{#if}}`, and
comments, so `views.c` pre-rendered repeated markup into opaque HTML
blobs. On `tam:paths` the template could not group, reorder, or
restyle individual links: 44 paths produced 44 jump links in index
order plus 44 "Open this path" card links (88 link stops, 751 lines
at pipe width 80), with jump order disagreeing with the grouped card
order.

Outcome: one list construct in the engine (`{{#each}}`), structured
data from `views.c`, and a compact category-first index page. The
path title is the link; outcome/prerequisites stay on each path's own
page. Measured result at width 80: 283 lines, 51 link stops (7
category jumps + 44 path links + breadcrumb). Other views
(catalog, topics, hubs, topic guide, single path) are unchanged.

## Baseline and dependencies

- Engine: `src/template.c/.h` single forward scan with a condition
  stack; callers in `src/views.c` (6 template loads) and
  `src/discovery.c` (search); 7 shipped templates in `templates/`.
- Confirmed traps handled: index freed before render, raw-vs-encoded
  id anchor mismatch, card link dropping `&level=`.
- Tests: `tests/test_template.c` harness existed; `tests/run.lua`
  custom-template override test and `tests/guide.lua` paths checks
  bound the page wording.

## Implementation and handoff

- **TCK40.1 Engine tests first** (`tests/test_template.c`): flat and
  nested `#each`, scope fallback, shadowing, `#if` inside `#each`,
  empty/missing lists, `@index/@first/@last/@count`, TEXT vs HTML
  escaping in loops, unknown variables literal, malformed/unclosed
  blocks and depth limit without crash, old templates byte-identical
  through the wrapper. Red before the change (missing API), green
  after.
- **TCK40.2 Engine** (`src/template.h/.c`): borrowed-string context
  API (`tam_template_render_context`), recursive range renderer,
  `tam_template_render` kept as a wrapper. No expressions, filters,
  sorting, or partials; parent fields are prefixed
  (`category_title`) instead of `../` syntax. Committed separately
  as the checkpoint before any view changed.
- **TCK40.3 Paths page** (`src/views.c`, `templates/paths.html`,
  `tests/guide.lua`): `categories[]` (non-empty, fixed order, Other
  last) with nested `paths[]`, plus flat `paths[]` in page order.
  `href` preserves `&level=`; one `anchor` field feeds both id and
  fragment. Deprecated blob variables stay bound for custom
  templates; the no-template fallback uses the same compact layout.

Verification: `build/test_template` green (also under ASan/UBSan);
sanitized binary clean across all templated views plus fallback and
level variants; `make corpus-check` passes (2270 pages, guide tests
included); page checks — each of 44 paths exactly once in category
then index order, 7 category jumps, no `{{` left, level/no-level
hrefs — plus fixture indexes for 0 paths, 1 path with an
url-encoding id and HTML-special characters, unknown category
landing in Other last, markup in prerequisites preserved, and an
old-style custom template still rendering. Widths 60/120 verified by
PTY first-screen capture (`--pipe` fixes width 80). See the W55 work
record for measured numbers and limits.

## Acceptance and limits

Done on `dev` at command 0.85.0. Completion of source work is not
packaged acceptance, deployment, or release; Test/Run/Release still
need the developer's word for an exact candidate.

Deferred follow-ups, each its own developer-approved change:

- Migrate other views to loops one at a time (single path `steps`,
  then catalog/topics, hubs, topic-guide matches).
- Drop the deprecated blob variables once custom templates are
  expected to use lists.
- A short `time_short` data field if the full time sentence still
  reads heavy on the index; not a template filter.
- Partials, only if the same card markup is needed by two templates.

## Disposition

Completed 2026-12-14 at command 0.85.0. Evidence: W55 work record;
commits for the engine checkpoint and the paths page.
