#!/usr/bin/env lua5.5
-- Unit tests for tools/report-corpus-metrics.lua and the build-index
-- metrics computation behind metrics.json (P08).

local src = debug.getinfo(1, "S").source:match("^@(.*)$") or arg[0]
local tests_dir = src:match("^(.*)/[^/]+$") or "."
local REPO = tests_dir == "." and ".." or (tests_dir:match("^(.*)/[^/]+$") or ".")
package.path = REPO .. "/tools/lib/?.lua;" .. REPO .. "/tools/?.lua;" .. REPO .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local json = require("tam.json")
local T = require("test")
local build_index = dofile(posix.join(REPO, "tools/build-index.lua"))
local report = dofile(posix.join(REPO, "tools/report-corpus-metrics.lua"))

local S = T.suite("test_corpus_metrics")

local function sec(level, text, extra)
    local s = { attrs = { ["data-level"] = level }, text = { text } }
    if extra then for k, v in pairs(extra) do s[k] = v end end
    return s
end

local function fixture_pages()
    local doc = build_index.LearningHTML(table.concat({
        "<html><head><title>T</title></head><body>",
        '<section data-level="novice">one two three</section>',
        '<section data-level="expert">four five</section>',
        '<details class="q"><summary>q?</summary>answer</details>',
        '<tam-sandbox><tam-cmd match="x">run</tam-cmd></tam-sandbox>',
        '<cite data-ref="r1">source</cite>',
        '<a href="b/b.html">b</a> <a href="https://example.com/x">ext</a>',
        "</body></html>",
    }, "\n"))
    return doc
end

S.test("page_metrics counts words, levels, sandbox, quiz, cites and orphans", function()
    local a = build_index.metric_page("a/index.html", "tutorial", fixture_pages())
    T.eq(a.novice_words, 3)
    T.eq(a.expert_words, 2)
    T.eq(a.sandbox, true)
    T.eq(a.quiz, true)
    T.eq(a.citations, 1)
    local b = build_index.metric_page("b/b.html", "tutorial",
        build_index.LearningHTML("<html><body>hello world</body></html>"))
    local c = build_index.metric_page("glossary/x.html", "glossary",
        build_index.LearningHTML("<html><body>term</body></html>"))
    local metrics = build_index.page_metrics({ a, b, c })
    T.eq(metrics.totals.pages, 3)
    T.eq(metrics.totals.substantive_pages, 2)
    T.eq(metrics.totals.sandbox_pages, 1)
    T.eq(metrics.totals.quiz_pages, 1)
    T.eq(metrics.totals.cited_pages, 1)
    T.eq(metrics.totals.citations, 1)
    T.eq(metrics.totals.median_expert_words_substantive, 2)
    -- a/index.html links b/b.html; nothing links a or the glossary term.
    T.eq(metrics.orphan_paths, { "a/index.html", "glossary/x.html" })
    T.eq(metrics.sections[1].name, "a")
    T.eq(metrics.sections[2].name, "b")
    T.eq(metrics.sections[3].name, "glossary")
    T.eq(metrics.sections[3].pages, 1)
end)

S.test("report formats a table with totals", function()
    local metrics = build_index.page_metrics({
        build_index.metric_page("a/index.html", "", build_index.LearningHTML("<html><body>x y</body></html>")),
    })
    local text = report.format_table(metrics)
    T.contains(text, "TOTAL")
    T.contains(text, "Substantive (not glossary/bibliography): 1 pages, 2 words")
    T.contains(text, "Orphan paths: 1")
end)

S.test("main reports a missing metrics file plainly", function()
    T.eq(report.main({ "/nonexistent/metrics.json" }), 1)
end)

return S
