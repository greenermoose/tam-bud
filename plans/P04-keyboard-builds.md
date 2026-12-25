# P04 — Build the keyboard libraries in order

**Status** — Planned. Next: KB28, which can start: tam-twig KB10 and KB20
are done. The version is set when it lands.

## Goal

A clean source build of Tamlinux links every keyboard program against the
matching libtam archives.

## Slices

One prompt does one slice. Take the first `todo` slice whose needs are done.
The [slice
order](https://github.com/greenermoose/tamlinux/blob/dev/plans/P40-keyboard-actions.md#slice-order)
covers the other repositories. If other work has taken a version, use the
next free one and keep the KB number.

### KB28 — Check the keyboard libraries in builds (set when it lands)

- **Status:** todo
- **Who:** agent
- **Needs:** KB10, KB20
- **Claim:** source-build.json, grow/, tests/grow/
- **Do:** Build libtam-actions.a and libtam-keymap.a before the programs
  that link them. Check that the packaged tam-macro and tam-input need no
  libxkbcommon. Leave the ecosystem package alone while other programs use
  it (P35).
- **Check:** make test-grow and make check.
- **Done when:** A clean staged build passes in order, and a wrong order
  fails with a clear message.

## Dependencies, risks and open points

No new package. Other bootstrap and Guide work continues in the meantime.
