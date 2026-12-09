# R2: Full corpus audit

- **Date:** 2026-12-09
- **Reviewer:** GitHub Copilot CLI 1.0.123, Auto mode
- **Revision:** `b1e62d23b7123da9df94f2e592b34733ea2a78af`
- **Scope:** Volume 0 knowledge corpus, assembled cross-volume corpus, corpus
  authoring and audit rules, corpus build/lint/tooling, and the earlier review
  and work-record follow-through. The C reader implementation and product
  component code were outside this corpus-focused review except where they
  directly determine corpus rendering or authority.

## Summary

The assembled Guide passes its native lint, link, rendering and corpus-tool
checks. Volume 0 is internally consistent with the checked command and corpus
versions, and the repository's corpus tooling also passes its unit and
check-repo gates. One public-boundary/style mismatch remains in the developer
identity pages: the corpus's first mention of Fred does not use the full-name
and role form required by its own authoring rules.

## Findings

### 1. Developer-name first mention omits full name and title (low)

- **Where:** [About the project](../knowledge/tamlinux/about.html#L19),
  [Developer](../knowledge/tamlinux/developer.html#L14)
- **What:** The first mention names Fred as "Fred" rather than giving "Fred
  Horch" and the role "Tamlinux developer". The developer page also has no
  full-name sentence even though it is linked from the first mention.
- **Evidence:** `docs/corpus-authoring.md` requires the first mention on a
  public page to give the full name and title, for example "Fred Horch is the
  Tamlinux developer", and then permits "Fred" afterwards.
- **Fix:** Add a full-name and developer-role sentence to the first project
  mention or the linked developer page, then keep later references in
  "Fred"/role form as the rule requires.
- **Status:** open

## Verified correct

- The assembled corpus contains 2,267 parsed and rendered pages and passed
  0 broken-link checks.
- `make corpus-and-test` passed the corpus build, guide tests and corpus
  tooling unit tests.
- `make corpus-and-test` completed `luajit tools/check-repo.lua`.
- Volume 0 corpus files total 62 HTML pages at revision
  `b1e62d23b7123da9df94f2e592b34733ea2a78af`; its corpus version is `0.160.1`.
- The command version authority is `0.80.1`.
- A LaTeX construction search in Volume 0 and Volume 1 found no matching
  LaTeX document or formula markup.
- Public-boundary searches found no private repository names, session IDs,
  conversation identifiers or real-home paths in the corpus sources; existing
  `/home/alex` sandbox fixtures are authorized example paths.
- The stale `tam-nut` statements in Volume 1 are cross-volume status drift,
  recorded in the tam-alot R2 review; Volume 0's bud page states the correct
  transition as a living state.

## Verification

- `make corpus-and-test`: passed; 2,267 pages parsed/rendered, 0 broken
  links, guide and tooling tests passed.
- `make corpus-check` in the sibling tam-alot checkout: passed with the same
  assembled Guide and 2,267 pages.
- `tam show --pipe` rendered the tam-alot terminology page successfully.
  Direct `tam:welcome` discovery was unavailable from the installed source
  context and was therefore not used as evidence.

## Limits

- This review did not modify or bump the corpus.
- It did not independently verify every factual statement against the full
  product fleet. It focused on rules, recent changed surfaces, prior audit
  follow-through and a representative cross-volume sample.
- The existing R1 review in this repository remains separate evidence for C
  command, pager and source-upgrade code.
