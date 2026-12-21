# AI blame

This file says how tam-bud records which AI did what: which harness and
model did each piece of work, what it was asked, and which commits came
of it. The repository follows the
[Tamlinux AI blame standard](https://github.com/greenermoose/tamlinux/blob/main/work/ai-blame-standard.md).

Work is handed from session to session in `work/`, as `work/README-work`
describes:

- `work/WHATNOW` says what was just done and what comes next, in detail.
  A new session reads it first.
- Each work session has one plain-text record, `work/W<number>-<name>`.
  It names the AI harness and model with the version checked at the
  time, quotes the prompts that steered the work, lists its commits, and
  says what failed.
- Commits made with AI help carry `Co-authored-by:`, `AI-Tool:` and
  `AI-Model:` trailers, so `git log` and `git blame` show which AI wrote
  each line.
- Transcripts are kept privately by the author.

The source installation of the systemd session and capture portal development record is [here](work/W14-systemd-portal-install).

Codex 0.173.0 with gpt-6.2-sol assisted with the
[pinned corpus inputs](work/W19-pinned-corpus-inputs).

Codex 0.173.0 with gpt-6.2-sol assisted with the
[LuaJIT test migration](work/W22-luajit-tests).

Claude Code 2.1.346 with claude-sonnet-5-5 set the
[0.7.26 corpus version and tam-alot pin](work/W46-0.7.26-corpus-and-pin).

Claude Code 2.1.346 with claude-sonnet-5-5 let
[Grow accept the LuaJIT session owner](work/W47-grow-lua-session-owner).

Codex 0.177.3 with gpt-6.2-sol assisted with the [test fixture fix](work/W48-isolate-install-guard).

Codex 0.179.0 with gpt-6.2-sol assisted with the
[Gentoo bootstrap](work/W91-gentoo-bootstrap).

Antigravity (agy) with Gemini Helium (High) assisted with the
[Gentoo Grow pkg-config search fix](work/W92-gentoo-pkg-config).
