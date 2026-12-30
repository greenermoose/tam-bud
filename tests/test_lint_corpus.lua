#!/usr/bin/env lua5.5
-- Tests for tools/lint-corpus.lua, run on small fixture trees.

local src = debug.getinfo(1, "S").source:match("^@(.*)$") or arg[0]
local tests_dir = src:match("^(.*)/[^/]+$") or "."
local REPO = tests_dir == "." and ".." or (tests_dir:match("^(.*)/[^/]+$") or ".")
package.path = REPO .. "/tools/lib/?.lua;" .. REPO .. "/tools/?.lua;" .. REPO .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local T = require("test")
local lint_mod = dofile(posix.join(REPO, "tools/lint-corpus.lua"))

local S = T.suite("test_lint_corpus")

local RENDER_C = [[static const struct { const char *name; unsigned cp; } entities[] = {
    {"amp", '&'}, {"lt", '<'}, {"gt", '>'}, {"rarr", 0x2192},
    {NULL, 0}
};
]]

local TAM_C = [[if (strcmp(arg, "show") == 0) {
if (strcmp(arg, "install") == 0) {
]]

local INSTALL_C = [[if (strcmp(sub, "list") == 0) {
    return list();
}
/* padding */
/* padding */
/* padding */
/* padding */
if (strcmp(sub, "plan") == 0) {
    fprintf(stderr, "'plan' is not implemented yet\n");
}
]]

local function run_lint(page, opts)
    opts = opts or {}
    local path = opts.path or "t.html"
    local sources = opts.sources
    if sources == nil then sources = true end
    local titles = opts.titles
    local mentions = opts.mentions
    local mentions_extended = opts.mentions_extended
    local args = opts.args

    local out, err, rc
    T.with_tempdir(function(root)
        local target = posix.join(root, "knowledge", path)
        posix.makedirs(posix.dirname(target))
        assert(posix.write_file(target, page))
        for rel, content in pairs(opts.extra or {}) do
            local extra = posix.join(root, "knowledge", rel)
            posix.makedirs(posix.dirname(extra))
            assert(posix.write_file(extra, content))
        end
        local tools = posix.join(root, "tools")
        if titles ~= nil or mentions ~= nil then
            posix.makedirs(tools)
        end
        if titles ~= nil then
            assert(posix.write_file(posix.join(tools, "glossary-title-allowlist.tsv"), titles))
        end
        if mentions ~= nil then
            assert(posix.write_file(posix.join(tools, "first-mention-terms.tsv"), mentions))
        end
        if mentions_extended ~= nil then
            assert(posix.write_file(posix.join(tools, "first-mention-terms-extended.tsv"), mentions_extended))
        end
        local src_dir = posix.join(root, "src")
        posix.makedirs(src_dir)
        if sources then
            assert(posix.write_file(posix.join(src_dir, "render.c"), opts.render or RENDER_C))
        end
        assert(posix.write_file(posix.join(src_dir, "tam.c"), TAM_C))
        assert(posix.write_file(posix.join(src_dir, "install.c"), INSTALL_C))

        local buf_out, buf_err = {}, {}
        local fake_out = {
            write = function(_, ...)
                for i = 1, select("#", ...) do buf_out[#buf_out + 1] = tostring(select(i, ...)) end
            end,
            flush = function() end,
        }
        local fake_err = {
            write = function(_, ...)
                for i = 1, select("#", ...) do buf_err[#buf_err + 1] = tostring(select(i, ...)) end
            end,
            flush = function() end,
        }
        T.with_patch(io, "stdout", fake_out, function()
            T.with_patch(io, "stderr", fake_err, function()
                local argv = { "--root", root }
                for _, a in ipairs(args or {}) do argv[#argv + 1] = a end
                rc = lint_mod.main(argv)
            end)
        end)
        out = table.concat(buf_out)
        err = table.concat(buf_err)
    end)
    return { stdout = out, stderr = err, returncode = rc }
end

local function check(page, expected, status, path)
    local result = run_lint(page, { path = path or "t.html" })
    local exp_str = #expected == 0 and "" or (table.concat(expected, "\n") .. "\n")
    T.eq(result.stdout, exp_str)
    T.eq(result.returncode, status)
end

local function finding(rule, message, line, page)
    return string.format("%s:%d: %s: %s", page or "knowledge/t.html", line or 1, rule, message)
end

S.test("libtam entity table handles two-code-point names and rejects unknown names", function()
    local result = run_lint("<p>&NotEqualTilde; &unknownLocalEntity;</p>", {
        render = [[static const html_entity_t html_entities[] = {
    {"NotEqualTilde", 0x2242, 0x338},
};]],
    })
    T.eq(result.returncode, 1)
    T.eq(result.stdout,
        finding("ENTITY", "entity &unknownLocalEntity; is not decoded by the renderer") .. "\n")
end)

S.test("heading prefix with inline markup", function()
    check("<h2><em>Beginner</em>: Commands</h2>",
        { finding("LEVEL-PREFIX", "level heading prefixes are generated; remove the hand-typed prefix"),
          finding("VOCAB", "use novice (or a plain description) instead of beginner") }, 1)
    check("<h2>Beginning commands</h2>", {}, 0)
end)

S.test("quiz requires summary and answer", function()
    check('<details class="q open"><p>Answer</p></details>',
        { finding("QUIZ", "details.q requires a summary") }, 1)
    check('<details class="q"><summary><i>Question?</i></summary>  <p> </p></details>',
        { finding("QUIZ", "details.q requires a nonempty answer body") }, 1)
    check('<details class="q"><summary><i>Question?</i></summary><p><em>Answer</em></p></details>', {}, 0)
    check('<details class="hint"><summary>Hint?</summary></details>', {}, 0)
end)

S.test("quiz questions are italicized", function()
    check('<details class="q"><summary>Question?</summary><p>Answer</p></details>',
        { finding("QUIZ-STYLE", "quiz question must be italicized: <summary><i>question?</i></summary>") }, 1)
    check('<details class="q open"><summary>Question?</summary><p>Answer</p></details>',
        { finding("QUIZ-STYLE", "quiz question must be italicized: <summary><i>question?</i></summary>") }, 1)
    check('<details class="q"><summary><i>Question?</i></summary><p>Answer</p></details>', {}, 0)
    check('<details class="q"><summary><em>Question?</em></summary><p>Answer</p></details>', {}, 0)
    check('<details class="q"><summary><i>What does <code>|</code> do?</i></summary><p>Answer</p></details>', {}, 0)
    check('<details class="q"><summary><i>Question?</i> extra</summary><p>Answer</p></details>',
        { finding("QUIZ-STYLE", "quiz question must be italicized: <summary><i>question?</i></summary>") }, 1)
end)

S.test("pages do not link to themselves", function()
    check('<p><a href="t.html">This page</a></p>',
        { finding("SELF-LINK", "link points at this page; link elsewhere or write plain text") }, 1)
    check('<p><a href="t.html?level=2">This page</a></p>',
        { finding("SELF-LINK", "link points at this page; link elsewhere or write plain text") }, 1)
    check('<p><a href="other.html">Another page</a></p>', {}, 0)
    check('<p><a href="#section">Same page fragment</a></p>', {}, 0)
    check('<p><a href="glossary/t/tty.html">TTY</a></p>', {}, 0)
    check('<p><a href="glossary/t/t.html">This page</a></p>', {
        finding("SELF-LINK", "link points at this page; link elsewhere or write plain text",
            1, "knowledge/glossary/t/t.html"),
    }, 1, "glossary/t/t.html")
end)

S.test("canonical meta tags are bounded when present", function()
    local good = '<meta name="topic" content="good-id"><meta name="summary" content="A short summary">'
    check(good, {}, 0)
    local cases = {
        { '<meta name="topic" content="">', "topic meta is not a stable ID slug" },
        { '<meta name="topic" content="Bad_ID">', "topic meta is not a stable ID slug" },
        { '<meta name="summary" content="">', "summary meta is empty" },
        { '<meta name="summary" content="first&#10;second">', "summary meta must be one line" },
        { '<meta name="summary" content="' .. string.rep("x", 161) .. '">',
          "summary meta is 161 characters; maximum is 160" },
    }
    for i = 1, #cases do
        check(cases[i][1], { finding("META", cases[i][2]) }, 1)
    end
    check("<p>No meta block</p>", {}, 0)
end)

S.test("risk labels required for privileged commands", function()
    local commands = {
        "sudo true", "pkexec true", "pacman -S example", "pacman -Rns example",
        "pacman -U example.pkg.tar.zst", "pacman --sync example", "limine-install",
        "mkinitcpio -P", "efibootmgr -v",
    }
    for i = 1, #commands do
        local command = commands[i]
        check('<pre data-risk="read-only"><code>' .. command .. '</code></pre>',
            { finding("RISK", 'privileged, package or boot commands require data-risk="system" or "boot"') }, 1)
        for _, risk in ipairs({ "system", "boot" }) do
            check('<pre data-risk="' .. risk .. '">' .. command .. '</pre>', {}, 0)
        end
    end
    check('<pre>pacman -Q example</pre><p>sudo is a privileged command.</p>', {}, 0)
    check('<!-- <pre>pkexec true</pre> -->', {}, 0)
end)

-- A: entities
S.test("a1 known and numeric entities pass", function()
    check("<p>Fine &amp; dandy &rarr; ok &#8594;</p>", {}, 0)
end)

S.test("a2 unknown entity", function()
    check("<p>a &times; b</p>",
        { finding("ENTITY", "entity &times; is not decoded by the renderer") }, 1)
end)

S.test("a3 comment ignored", function()
    check("<!-- &times; -->", {}, 0)
end)

-- B: LaTeX
S.test("b1 dollar math", function()
    check([[<p>$2 \times 3$</p>]], { finding("LATEX", "LaTeX is not rendered") }, 1)
end)

S.test("b2 pre ignored", function()
    check([[<pre>echo "$A\n$B"</pre>]], {}, 0)
end)

S.test("b3 prices pass", function()
    check("<p>costs $5 and $6</p>", {}, 0)
end)

S.test("b4 bare command", function()
    check([[<p>x \approx y</p>]], { finding("LATEX", "LaTeX is not rendered") }, 1)
end)

-- C: private references
S.test("c1 generic homes pass", function()
    check("<p>/home/alex/src and /home/user/x</p>", {}, 0)
end)

S.test("c2 other home", function()
    check("<p>/home/bob/src</p>",
        { finding("PRIVATE", "private reference: /home/bob") }, 1)
end)

S.test("c3 private repository", function()
    check("<p>see config-fred-tamlinux</p>",
        { finding("PRIVATE", "private reference: config-fred-tamlinux") }, 1)
end)

S.test("c3b tamlinux-private repository", function()
    check("<p>see tamlinux-private</p>",
        { finding("PRIVATE", "private reference: tamlinux-private") }, 1)
end)

S.test("c4 public repository passes", function()
    check("<p>ecosystem-fred-tamlinux registry</p>", {}, 0)
end)

S.test("c5 uuid", function()
    local uuid = "3abd7a9c-1111-2222-3333-444455556666"
    check("<p>id " .. uuid .. "</p>",
        { finding("PRIVATE", "private reference: " .. uuid) }, 1)
end)

-- D: internal identifiers
S.test("d1 decision id", function()
    check("<p>Decision D131 says</p>",
        { finding("INTERNAL-ID", "internal identifier D131; state the reasoning instead") }, 1)
end)

S.test("d2 virtue id", function()
    check("<p>Virtue V11</p>",
        { finding("INTERNAL-ID", "internal identifier V11; state the reasoning instead") }, 1)
end)

S.test("d3 attribute values ignored", function()
    check('<meta name="keywords" content="v11, D53">', {}, 0)
end)

S.test("d4 short ids pass", function()
    check("<p>ACPI D3 and DDR4</p>", {}, 0)
end)

-- E: subcommands
S.test("e1 known and hyphenated pass", function()
    check("<p><code>tam show</code> and <code>tam-deploy status</code></p>", {}, 0)
end)

S.test("e2 unknown subcommand", function()
    check("<p><code>tam browse</code></p>",
        { finding("SUBCOMMAND", "tam browse is not a tam subcommand") }, 1)
end)

S.test("e3 prose ignored", function()
    check("<p>run tam browse in prose</p>", {}, 0)
end)

S.test("e4 help option passes", function()
    check("<pre>tam --help</pre>", {}, 0)
end)

S.test("e5 version output passes", function()
    check("<pre>tam command 0.25.1 (dev abc1234)</pre>", {}, 0)
end)

-- F: install verbs
S.test("f1 verb and option pass", function()
    check("<p><code>tam install list</code> and <code>tam install --json</code></p>", {}, 0)
end)

S.test("f2 unknown install verb", function()
    check("<p><code>tam install inspect</code></p>",
        { finding("INSTALL-VERB", "tam install inspect is not an install verb") }, 1)
end)

-- G: stubs
S.test("g1 stub written as working", function()
    check("<p><code>tam install plan</code> computes a plan.</p>",
        { finding("STUB", "tam install plan is not implemented; mark it planned") }, 1)
end)

S.test("g2 stub marked planned", function()
    check("<li><code>tam install plan</code> (planned)</li>", {}, 0)
end)

-- H: worktrees
S.test("h1 worktree elsewhere", function()
    check("<p>Use a Git worktree.</p>",
        { finding("WORKTREE", "worktrees are mentioned only in programming/c/toolchains.html") }, 1)
end)

S.test("h2 worktree on toolchains page", function()
    check("<p>Use a Git worktree.</p>", {}, 0, "programming/c/toolchains.html")
end)

-- H2: SUPER as desktop modifier (D217)
S.test("h3 super chord elsewhere", function()
    check("<p>Press SUPER + K.</p>",
        { finding("SUPER-MOD", "call the desktop modifier Meta (D217); SUPER only in meta-key history") }, 1)
end)

S.test("h4 super allowed on meta-key page", function()
    check("<p>Tiling WMs adopted <code>SUPER</code>.</p>", {}, 0, "desktop/meta-key.html")
end)

S.test("h5 meta chord ok", function()
    check("<p>Press Meta + K.</p>", {}, 0)
end)

-- I: ordering and errors
S.test("i1 findings sorted by line", function()
    check("<p>a &times; b</p>\n<p>/home/bob</p>", {
        finding("ENTITY", "entity &times; is not decoded by the renderer"),
        finding("PRIVATE", "private reference: /home/bob", 2),
    }, 1)
end)

S.test("i2 missing source", function()
    local result = run_lint("<p>x</p>", { sources = false })
    T.eq(result.stdout, "")
    T.eq(result.returncode, 2)
    T.contains(result.stderr, "src/render.c")
end)

-- J: glossary titles
S.test("j1 bare acronym title flagged", function()
    check("<title>SHA-256</title>", {
        finding("GLOSSARY-TITLE",
            'bare acronym title "SHA-256"; write "ACRONYM (Meaning)" or allowlist it in tools/glossary-title-allowlist.tsv',
            1, "knowledge/glossary/s/sha-256.html"),
    }, 1, "glossary/s/sha-256.html")
end)

S.test("j2 expanded title passes", function()
    check("<title>SHA-256 (Secure Hash Algorithm 256-bit)</title>", {}, 0, "glossary/s/sha-256.html")
end)

S.test("j3 allowlisted title passes", function()
    local result = run_lint("<title>BLAKE2</title>", {
        path = "glossary/b/blake2.html",
        titles = "BLAKE2\thash function name\n",
    })
    T.eq(result.stdout, "")
    T.eq(result.returncode, 0)
end)

S.test("j4 title check ignores other pages", function()
    check("<title>SHA-256</title>", {}, 0)
    check("<title>SHA-256</title>", {}, 0, "glossary/s/index.html")
end)

-- K: curated first mentions
S.test("k1 unlinked first mention flagged", function()
    local result = run_lint("<p>TTY is old.</p>", { mentions = "TTY\tglossary/t/tty.html\n" })
    T.eq(result.stdout,
        'knowledge/t.html:1: FIRST-MENTION: first "TTY" mention must link to glossary/t/tty.html; see tools/first-mention-terms.tsv\n')
    T.eq(result.returncode, 1)
end)

S.test("k2 linked first mention passes", function()
    local result = run_lint('<p><a href="glossary/t/tty.html">TTY</a> is old.</p>',
        { mentions = "TTY\tglossary/t/tty.html\n" })
    T.eq(result.stdout, "")
    T.eq(result.returncode, 0)
end)

S.test("k3 code mention is not prose", function()
    local result = run_lint("<pre>TTY</pre>", { mentions = "TTY\tglossary/t/tty.html\n" })
    T.eq(result.stdout, "")
    T.eq(result.returncode, 0)
end)

S.test("k4 glossary and hub pages skipped", function()
    local pg = "<p>TTY is old.</p>"
    for _, path in ipairs({ "glossary/t/tty.html", "desktop/index.html" }) do
        local result = run_lint(pg, { path = path, mentions = "TTY\tglossary/t/tty.html\n" })
        T.eq(result.stdout, "")
        T.eq(result.returncode, 0)
    end
end)

S.test("k5 first mention in the other volume need not link", function()
    local result = run_lint("<p>TTY is old.</p>", {
        mentions = "TTY\tglossary/t/tty.html\n",
        extra = {
            ["volume1-pages.tsv"] = "volume1_path\tvolume0_source_page\tclassification\tnotes\n"
                .. "glossary/t/tty.html\tdesktop/index.html\tneutral-keep\t\n",
        },
    })
    T.eq(result.stdout, "")
    T.eq(result.returncode, 0)
end)

S.test("k6 declared target present here still must be linked", function()
    local result = run_lint("<p>TTY is old.</p>", {
        mentions = "TTY\tglossary/t/tty.html\n",
        extra = {
            ["volume1-pages.tsv"] = "volume1_path\tvolume0_source_page\tclassification\tnotes\n"
                .. "glossary/t/tty.html\tdesktop/index.html\tneutral-keep\t\n",
            ["glossary/t/tty.html"] = "<p>TTY.</p>",
        },
    })
    T.eq(result.stdout,
        'knowledge/t.html:1: FIRST-MENTION: first "TTY" mention must link to glossary/t/tty.html; see tools/first-mention-terms.tsv\n')
    T.eq(result.returncode, 1)
end)

-- R: review mode (extended first-mention list)
S.test("r1 extended term ignored without --review", function()
    local result = run_lint("<p>GIMPLE is new.</p>", {
        mentions = "TTY\tglossary/t/tty.html\n",
        mentions_extended = "GIMPLE\tglossary/g/gimple.html\n",
    })
    T.eq(result.stdout, "")
    T.eq(result.returncode, 0)
end)

S.test("r2 extended term flagged with --review", function()
    local result = run_lint("<p>GIMPLE is new.</p>", {
        args = { "--review" },
        mentions = "TTY\tglossary/t/tty.html\n",
        mentions_extended = "GIMPLE\tglossary/g/gimple.html\n",
    })
    T.eq(result.stdout,
        'knowledge/t.html:1: FIRST-MENTION: first "GIMPLE" mention must link to glossary/g/gimple.html; see tools/first-mention-terms-extended.tsv\n')
    T.eq(result.returncode, 1)
end)

S.test("r3 extended term linked passes review", function()
    local result = run_lint('<p><a href="glossary/g/gimple.html">GIMPLE</a> is new.</p>', {
        args = { "--review" },
        mentions = "TTY\tglossary/t/tty.html\n",
        mentions_extended = "GIMPLE\tglossary/g/gimple.html\n",
    })
    T.eq(result.stdout, "")
    T.eq(result.returncode, 0)
end)

S.test("r4 short list still enforced in review mode", function()
    local result = run_lint("<p>TTY is old.</p>", {
        args = { "--review" },
        mentions = "TTY\tglossary/t/tty.html\n",
        mentions_extended = "GIMPLE\tglossary/g/gimple.html\n",
    })
    T.eq(result.stdout,
        'knowledge/t.html:1: FIRST-MENTION: first "TTY" mention must link to glossary/t/tty.html; see tools/first-mention-terms.tsv\n')
    T.eq(result.returncode, 1)
end)

-- L: level metadata
S.test("l1 valid levels pass", function()
    check('<meta name="level" content="novice, learner, expert">', {}, 0)
    check('<meta name="level" content="expert">', {}, 0)
    check('<meta name="level" content="">', {}, 0)
end)

S.test("l2 retired level values flagged", function()
    check('<meta name="level" content="advanced">', {
        finding("META", 'unknown level "advanced" (expected novice, learner, or expert)'),
    }, 1)
    -- "intermediate" is a normal English word (e.g. intermediate file), so
    -- VOCAB no longer flags it; the META rule still rejects it as a level value.
    check('<meta name="level" content="intermediate">', {
        finding("META", 'unknown level "intermediate" (expected novice, learner, or expert)'),
    }, 1)
end)

S.test("l3 level meta without content attribute flagged", function()
    check('<meta name="level" string="true">novice, learner, expert</meta>', {
        finding("META", "level meta must use a content attribute"),
    }, 1)
end)

-- M: new reliability checks
S.test("m1 escaped attribute quotes flagged", function()
    check('<p id=\\"bad\\">x</p>', {
        finding("ATTR", "escaped quote in HTML attribute; use normal quotes"),
    }, 1)
end)

S.test("m2 skills map level mismatch flagged", function()
    local page = '<table><tr id="accounts.expert"><td>Accounts</td><td>Expert (3)</td><td>Do thing</td><td><a href="security/accounts.html?level=2">Accounts</a></td></tr></table>'
    check(page, {
        finding("SKILLS-MAP", "row declares level 3 but links ?level=2", 1, "knowledge/skills/index.html"),
    }, 1, "skills/index.html")
end)

S.test("m3 skills map matching level passes", function()
    local page = '<table><tr id="accounts.expert"><td>Accounts</td><td>Expert (3)</td><td>Do thing</td><td><a href="security/accounts.html?level=3">Accounts</a></td></tr></table>'
    local result = run_lint(page, { path = "skills/index.html" })
    T.eq(result.stdout, "")
    T.eq(result.returncode, 0)
end)

S.test("m4 retired source path flagged", function()
    check('<p>See <code>desktop/session/hypr/tamlinux/bindings/media.lua</code>.</p>', {
        finding("SOURCE-PATH", "retired source path, helper, or stale rename note; cite the current owning source"),
    }, 1)
end)

S.test("m5 banned vocabulary flagged", function()
    check('<p>This is for beginners.</p>', {
        finding("VOCAB", "use novice (or a plain description) instead of beginner"),
    }, 1)
end)

S.test("m6 intermediate as normal prose is allowed", function()
    check('<p>LLVM IR is an intermediate representation.</p>', {}, 0)
end)

S.test("m7 captured-sample wording flagged", function()
    check('<p>The files are samples of a real recovery-test log.</p>', {
        finding("SAMPLE-LABEL", "sample output must not be described as a real log or machine capture"),
    }, 1)
end)

S.test("m8 empty explore block flagged", function()
    check('<h3>Explore</h3>\n<p>Inspect the thing using standard verification utilities:</p>\n<h3>Next</h3>', {
        finding("EXPLORE", "Explore section has no command or sandbox; add a real read-only example or remove it"),
    }, 1)
end)

S.test("m9 explore block with command passes", function()
    check('<h3>Explore</h3>\n<p>Inspect it:</p>\n<pre><code>uname -r</code></pre>\n<h3>Next</h3>', {}, 0)
end)

if arg and arg[0] and arg[0]:match("test_lint_corpus%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
