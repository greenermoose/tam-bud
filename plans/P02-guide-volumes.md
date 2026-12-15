# P02 · Move the command and split the Guide

**Status:** Done. Released in Tamlinux 0.7.27 (2026-12-13).

Tam-bud owns the command and the essential Guide. Tam-alot owns the
extended Guide and the curated tldr collection. The bootstrap builds
and installs Volume 0 from its own tree. The workstation and standalone
upgrader assemble the matching pair before activation.

Acceptance checks cover the static bootstrap, the full Guide and
both staged installations. The Guide keeps the original topic IDs
and source-relative paths. The file disposition is in
docs/migration-files.tsv.
