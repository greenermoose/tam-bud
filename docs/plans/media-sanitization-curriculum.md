# Media sanitisation curriculum

**Plan status:** Completed
**Reviewed:** 2026-11-30
**Scope:** Corpus-only content at corpus 0.142.0: a Security > Media
sanitisation hub, ten three-level teaching pages, one five-stage
`media-sanitization` goal path under stay-safe, glossary and bibliography
coverage for NIST SP 800-88 Rev. 2 / IEEE 2883 practice, `sanitization.*`
skill cells, and cross-links from Lifecycle, Storage and Security Practice.
Teaching exercises are paper decisions and labelled sample command output;
no live wipe, no install and no stage move. The command version is unchanged.
**Authority:** The developer asked to add a series about wiping data from
hard drives and other storage media that captures Muse’s notes and takes a
reader from no prior knowledge to expert understanding of standards and
techniques. He accepted Security as the canonical home and Compudopt-only
org naming (Sustainable Practice left unnamed as “a small refurbishing
shop”). This authorizes Develop work only; Test, Run, Release, install and
push remain his word.
**Next action:** None for implementation. Learner review and packaged
acceptance remain developer-directed.

Follow the [plan maintenance procedure](../plan-maintenance.md).

## Problem and agreed outcome

Donors trust a refurbisher when storage is securely erased and verified.
Deleting files or running a factory reset is not enough. The series teaches
NIST SP 800-88 Rev. 2 Clear, Purge and Destroy; IEEE 2883 techniques;
certificates; the USB-boot erase → verify → certificate → install workflow;
failed-wipe quarantine and destruction; commercial and open-source tools;
traps; verification versus validation; and precise wording for consumers and
paperwork. Compudopt is named only as the Blancco industry example.

## Baseline and dependencies

- Baseline at the start of work: command 0.73.0 / corpus 0.141.1 on `dev`.
- Authoring contract: `docs/corpus-authoring.md`, `docs/corpus-pedagogy.md`,
  `docs/corpus-style.md`, templates in `docs/templates/`.
- Canonical home: `security/media-sanitization/`. Keep
  `hardware/lifecycle/reuse-and-data.html` as the lifecycle overview and
  deepen it by linking into this series; align resale-to-stranger with Purge.

## Implementation and handoff

| Checklist | Slice | Paths and evidence |
| --- | --- | --- |
| TCK38.1 | Hub, teaching pages and path | `knowledge/security/media-sanitization/`, `knowledge/paths/media-sanitization.html`, Security hub link |
| TCK38.2 | Supporting corpus | Glossary and bibliography pages; revise `nist-800-88` and `reuse-and-data`; `sanitization.*` skills |
| TCK38.3 | Links, version and verification | Cross-links; corpus 0.142.0; plan index / roadmap / development contract; work record; corpus checks |

## Acceptance and limits

- [x] Security hub lists Media sanitisation; the path is stay-safe order 4;
  steps `media-sanitization:1..10` are contiguous.
- [x] Muse content is present; pages never claim “NIST certified” as a status
  (only as forbidden wording).
- [x] `reuse-and-data` remains step 6 of `hardware-lifecycle` and links here.
- [x] `make corpus` / corpus pipeline checks pass; reader spot checks pass;
  `sanitization.*` coverage shows pages and path; `make check-repo` passes
  after aligning `docs/repo-map.md` with the `playpen/` rename.
- [x] Develop only — no install, push, Test, Run or Release.

## Disposition

Completed 2026-11-30 at corpus 0.142.0 (W165). Learner review and packaged
acceptance remain developer-directed.
