#!/usr/bin/env lua5.5
-- Incremental results must agree with a fresh build, including failures.

local src = debug.getinfo(1, "S").source:match("^@(.*)$") or arg[0]
local tests_dir = src:match("^(.*)/[^/]+$") or "."
local REPO = tests_dir == "." and ".." or (tests_dir:match("^(.*)/[^/]+$") or ".")
package.path = REPO .. "/tools/lib/?.lua;" .. REPO .. "/tools/?.lua;" .. REPO .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local ffi = require("ffi")
local posix = require("tam.posix")
local json = require("tam.json")
local proc = require("tam.proc")
local T = require("test")
local pipeline = require("corpus_pipeline")

local S = T.suite("test_corpus_pipeline")

local INDEXES = {
    "index.tsv", "index.json", "index.parents.tsv", "index.kinds.tsv",
    "index.skills.tsv", "index.paths.tsv", "index.search.tsv",
    "index.anchors.tsv", "coverage.json",
}

local function page(title, track, parent, crumbs, prereqs)
    track = track or ""
    local metadata = { '<meta name="track" content="' .. track .. '">' }
    if parent ~= nil then
        metadata[#metadata + 1] = '<meta name="parent" content="' .. parent .. '">'
    end
    if prereqs ~= nil then
        metadata[#metadata + 1] = '<meta name="prereqs" content="' .. prereqs .. '">'
    end
    local links = { '<a href="index.html">Guide</a>' }
    if crumbs then
        for i = 1, #crumbs do
            links[#links + 1] = '<a href="' .. crumbs[i][1] .. '">' .. crumbs[i][2] .. '</a>'
        end
    end
    local nav = title == "Guide" and "" or
        ('<nav aria-label="Breadcrumb">' .. table.concat(links, " / ") .. " / " .. title .. "</nav>")
    return "<!doctype html><html><head><title>" .. title .. "</title>" ..
        '<meta name="topic" content="' .. title:lower():gsub(" ", "-") .. '">' ..
        '<meta name="summary" content="' .. title .. ' summary">' ..
        '<meta name="level" content="novice">' .. table.concat(metadata) ..
        "</head><body>" .. nav .. "<h1>" .. title .. "</h1></body></html>"
end

local function with_env(overrides, fn)
    local saved = {}
    for k, v in pairs(overrides) do
        saved[k] = os.getenv(k)
        if v == false then
            ffi.C.unsetenv(k)
        else
            ffi.C.setenv(k, tostring(v), 1)
        end
    end
    local res = { pcall(fn) }
    for k, old in pairs(saved) do
        if old == nil then
            ffi.C.unsetenv(k)
        else
            ffi.C.setenv(k, old, 1)
        end
    end
    if not res[1] then error(res[2], 0) end
    return table.unpack(res, 2)
end

local function capture_io(fn)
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
    local res
    T.with_patch(io, "stdout", fake_out, function()
        T.with_patch(io, "stderr", fake_err, function()
            res = fn()
        end)
    end)
    return res, table.concat(buf_out), table.concat(buf_err)
end

local function with_fixture(fn)
    local tldr_builder = posix.join(posix.dirname(posix.abspath(REPO)), "tam-alot/tools/build-tldr-index.lua")
    T.with_patch(pipeline, "TLDR_BUILDER", tldr_builder, function()
        T.with_tempdir(function(tmp)
            local root = posix.join(tmp, "tam")
            posix.makedirs(root)
            posix.copytree(posix.join(REPO, "tools"), posix.join(root, "tools"), function(name)
                return name == "__pycache__"
            end)
            local libtam_tam = posix.join(posix.dirname(posix.abspath(REPO)), "libtam/lua/tam")
            if posix.is_dir(libtam_tam) then
                posix.copytree(libtam_tam, posix.join(root, "tools/lib/tam"))
            end
            posix.makedirs(posix.join(root, "src"))
            posix.write_file(posix.join(root, "src/html_entities.inc"),
                [[static const html_entity_t html_entities[] = {
    {"amp", 38, 0}, {"gt", 62, 0}, {"lt", 60, 0}
};]])
            for _, name in ipairs({ "render.c", "tam.c", "install.c" }) do
                posix.copy_file(posix.join(REPO, "src", name), posix.join(root, "src", name))
            end
            local knowledge = posix.join(root, "knowledge")
            posix.makedirs(posix.join(knowledge, "use"))
            posix.write_file(posix.join(knowledge, "index.html"), page("Guide"))
            posix.write_file(posix.join(knowledge, "use/index.html"), page("Using", "use", "index.html"))
            posix.write_file(posix.join(knowledge, "version"), "0.39.0\n")
            posix.makedirs(posix.join(root, "tests"))
            posix.write_file(posix.join(root, "tests/guide.sh"), '#!/bin/sh\necho check >> build/global-count\n')
            local reader = posix.join(root, "reader")
            posix.write_file(reader, '#!/bin/sh\necho render >> "$(dirname "$0")/build/render-count"\nprintf "Page\\nRev 1 Last updated 2026-11-11 12:00\\n"\n')
            posix.chmod(reader, tonumber("755", 8))

            local env = {
                TAMLINUX_ROOT = posix.join(tmp, "none"),
                SKIP_COVERAGE_CHECK = "1",
                CORPUS_CACHE = "1",
            }
            local ctx = { tmp = tmp, root = root, reader = reader }

            function ctx.run_pipeline(mode, cached)
                mode = mode or "build"
                if cached == nil then cached = true end
                return with_env({ CORPUS_CACHE = cached and "1" or "0" }, function()
                    return capture_io(function()
                        return pipeline.run(root, mode, reader)
                    end)
                end)
            end

            function ctx.ok(mode, cached)
                local rc, out, err = ctx.run_pipeline(mode, cached)
                T.eq(rc, 0, out .. err)
                return out
            end

            function ctx.outputs()
                local out = {}
                for i = 1, #INDEXES do
                    local p = INDEXES[i]
                    out[p] = posix.read_file(posix.join(root, "knowledge", p))
                end
                out["component-coverage.json"] = posix.read_file(posix.join(root, "knowledge/component-coverage.json"))
                return out
            end

            function ctx.edit(rel, before, after)
                before = before or "</body>"
                after = after or "<p>Changed</p></body>"
                local p = posix.join(root, "knowledge", rel)
                local text = posix.read_file(p)
                local s, e = text:find(before, 1, true)
                T.ok(s ~= nil, "edit target not found: " .. before)
                posix.write_file(p, text:sub(1, s - 1) .. after .. text:sub(e + 1))
            end

            with_env(env, function()
                fn(ctx)
            end)
        end)
    end)
end

S.test("cached, uncached, and reference outputs match and noop preserves mtimes", function()
    with_fixture(function(ctx)
        ctx.ok("check")
        local baseline = ctx.outputs()
        local times = {}
        for p in pairs(baseline) do
            local st = posix.stat(posix.join(ctx.root, "knowledge", p))
            times[p] = { st.mtime_sec, st.mtime_nsec }
        end
        T.contains(ctx.ok("check"), "0 parsed, 0 rendered")
        local times_after = {}
        for p in pairs(baseline) do
            local st = posix.stat(posix.join(ctx.root, "knowledge", p))
            times_after[p] = { st.mtime_sec, st.mtime_nsec }
        end
        T.eq(times, times_after)

        ctx.ok("check", false)
        T.eq(baseline, ctx.outputs())

        local builder = pipeline.load_module("build-index")
        local rc = capture_io(function()
            return builder.reference_main(ctx.root)
        end)
        T.eq(rc, 0)
        T.eq(baseline, ctx.outputs())

        local coverage = pipeline.load_module("report-component-coverage")
        T.eq(json.decode(baseline["component-coverage.json"]), coverage.build_report(ctx.root, nil))
    end)
end)

S.test("restored mtime does not hide a content edit", function()
    with_fixture(function(ctx)
        ctx.ok("check")
        local p = posix.join(ctx.root, "knowledge/use/index.html")
        local st = posix.stat(p)
        ctx.edit("use/index.html", "Using", "Usage")
        local ts = ffi.new("struct timespec[2]")
        ts[0].tv_sec = st.atime_sec
        ts[0].tv_nsec = st.atime_nsec
        ts[1].tv_sec = st.mtime_sec
        ts[1].tv_nsec = st.mtime_nsec
        T.eq(ffi.C.utimensat(posix.AT_FDCWD, p, ts, 0), 0)

        T.contains(ctx.ok("check"), "1 parsed, 1 rendered")
        local cached = ctx.outputs()
        ctx.ok("check", false)
        T.eq(cached, ctx.outputs())
    end)
end)

S.test("invalid metadata and lint failures are not cached as success", function()
    with_fixture(function(ctx)
        ctx.ok("check")
        local baseline = ctx.outputs()
        ctx.edit("use/index.html", 'content="use"', 'content="bogus"')
        for _, cached in ipairs({ true, true, false }) do
            local rc, _, err = ctx.run_pipeline("check", cached)
            T.eq(rc, 1)
            T.contains(err, "unknown track")
        end
        T.eq(baseline, ctx.outputs())
        ctx.edit("use/index.html", 'content="bogus"', 'content="use"')
        ctx.edit("use/index.html", "</body>", "<p>the SUPER key</p></body>")
        local rc, _, err = ctx.run_pipeline("check")
        T.eq(rc, 1)
        T.contains(err, "SUPER")
    end)
end)

S.test("deletions, renames, and broken links are detected globally", function()
    with_fixture(function(ctx)
        ctx.edit("index.html", "</body>", '<a href="use/index.html">Using</a></body>')
        ctx.ok("check")
        local p = posix.join(ctx.root, "knowledge/use/index.html")
        local moved = posix.join(ctx.root, "knowledge/use/moved.html")
        assert(posix.rename(p, moved))
        local rc, _, err = ctx.run_pipeline("check")
        T.eq(rc, 1)
        T.contains(err, "broken internal link")
        ctx.edit("index.html", "use/index.html", "use/moved.html")
        ctx.ok("check")
        assert(posix.unlink(moved))
        ctx.edit("index.html", '<a href="use/moved.html">Using</a>', "")
        ctx.ok("check")
        T.not_contains(posix.read_file(posix.join(ctx.root, "knowledge/index.json")), "use/moved.html")
    end)
end)

S.test("link check rejects cross-page and dead fragments", function()
    with_fixture(function(ctx)
        ctx.edit("index.html", "</body>", '<h2 id="section">Section</h2></body>')
        ctx.edit("index.html", "</body>", '<a href="#section">Anchor</a></body>')
        ctx.ok("check")
        ctx.edit("index.html", '#section">Anchor', '#missing">Anchor')
        local rc, _, err = ctx.run_pipeline("check")
        T.eq(rc, 1)
        T.contains(err, "broken internal link: #missing")
        ctx.edit("index.html", '#missing">Anchor', 'use/index.html#section">Anchor')
        local rc2, _, err2 = ctx.run_pipeline("check")
        T.eq(rc2, 1)
        T.contains(err2, "broken internal link: use/index.html#section")
    end)
end)

S.test("link check checks optional generated targets", function()
    with_fixture(function(ctx)
        ctx.edit("index.html", "</body>", '<a href="tldr/index.tsv">Examples</a></body>')
        local rc = ctx.run_pipeline("check")
        T.eq(rc, 1)
        posix.makedirs(posix.join(ctx.root, "knowledge/tldr/pages"))
        ctx.ok("check")
    end)
end)

S.test("link check reads markup attributes and ignores example text", function()
    with_fixture(function(ctx)
        ctx.edit("index.html", "</body>",
            '<pre>&lt;link rel="stylesheet" href="style.css"&gt;</pre>' ..
            '<p data-href="metadata.html">Example</p>' ..
            '<!-- <a href="comment.html">Draft</a> --></body>')
        ctx.ok("check")
        ctx.edit("index.html", "</body>", '<a href = "missing.html">Broken</a></body>')
        local rc, _, err = ctx.run_pipeline("check")
        T.eq(rc, 1)
        T.contains(err, "broken internal link: missing.html")
    end)
end)

S.test("registry changes revalidate unchanged pages", function()
    with_fixture(function(ctx)
        ctx.ok()
        local registry = posix.join(ctx.root, "knowledge/learn/skills/skills.json")
        posix.makedirs(posix.dirname(registry))
        posix.write_file(registry, '{"version": 2}')
        for _, cached in ipairs({ true, false }) do
            local rc, _, err = ctx.run_pipeline("build", cached)
            T.eq(rc, 1)
            T.contains(err, "skills.json")
        end
    end)
end)

S.test("tools, rules, reader, and inventory changes invalidate", function()
    with_fixture(function(ctx)
        ctx.ok("check")
        -- A rule change must rerun the linter even though no HTML changed.
        local rules_path = posix.join(ctx.root, "src/html_entities.inc")
        local rtext = posix.read_file(rules_path)
        local s, e = rtext:find('{"amp",', 1, true)
        T.ok(s ~= nil)
        posix.write_file(rules_path, rtext:sub(1, s - 1) .. '{"amp-changed",' .. rtext:sub(e + 1))
        T.contains(ctx.ok("check"), "2 parsed")

        posix.write_file(ctx.reader, posix.read_file(ctx.reader) .. "# different reader\n")
        T.contains(ctx.ok("check"), "2 rendered")

        local product = posix.join(ctx.tmp, "product")
        posix.makedirs(posix.join(product, "src/commands/new-command"))
        with_env({ TAMLINUX_ROOT = product }, function()
            ctx.ok()
        end)
        local report = json.decode(posix.read_file(posix.join(ctx.root, "knowledge/component-coverage.json")))
        T.eq(report.counts.gap, 1)
        with_env({ TAMLINUX_ROOT = product, SKIP_COVERAGE_CHECK = "" }, function()
            local rc = ctx.run_pipeline("check")
            T.eq(rc, 1)
        end)
    end)
end)

S.test("tldr inputs are independent and missing outputs are restored", function()
    with_fixture(function(ctx)
        local md = posix.join(ctx.root, "knowledge/tldr/pages/common/demo.md")
        posix.makedirs(posix.dirname(md))
        posix.write_file(md, "# demo\n> First summary.\n")
        ctx.ok()
        local index = posix.join(ctx.root, "knowledge/tldr/index.tsv")
        local first = posix.read_file(index)
        ctx.edit("use/index.html")
        ctx.ok()
        T.eq(first, posix.read_file(index))
        posix.write_file(md, "# demo\n> Second summary.\n")
        ctx.ok()
        T.contains(posix.read_file(index), "Second summary.")
        posix.write_file(posix.join(ctx.root, "knowledge/index.tsv"), "corrupt\n")
        assert(posix.unlink(index))
        ctx.ok()
        T.contains(posix.read_file(posix.join(ctx.root, "knowledge/index.tsv")), "topic\tpath")
        T.contains(posix.read_file(index), "Second summary.")
    end)
end)

S.test("corrupt cache and concurrent processes recover", function()
    with_fixture(function(ctx)
        ctx.ok()
        local cache = posix.join(ctx.root, "build/corpus/state.json")
        for _, broken in ipairs({ "{", "[]", '{"payload":"{}","checksum":"wrong"}', "TAM_CACHE_V5 deadbeef\n{}" }) do
            posix.write_file(cache, broken)
            T.contains(ctx.ok(), "2 parsed")
        end
        local specs = {}
        for i = 1, 3 do
            specs[i] = {
                argv = { (arg and arg[-1]) or "lua5.5", posix.join(ctx.root, "tools/corpus_pipeline.lua"), "build", "--root", ctx.root },
                tag = i,
            }
        end
        local ok_pool, err_pool = proc.run_pool(specs, 3, function(_, res)
            if res.code ~= 0 then
                return false, (res.stdout or "") .. (res.stderr or "")
            end
            return true
        end)
        T.ok(ok_pool, tostring(err_pool))
        ctx.ok()
    end)
end)

S.test("shared work gives the same answers and passes errors on", function()
    local function answer(i) return { i, ("x"):rep(i * 40), i % 2 == 0 } end
    local alone, shared = pipeline.share_work(300, answer, 1), pipeline.share_work(300, answer, 7)
    T.eq(#shared, 300)
    T.eq(shared, alone)
    T.eq(pipeline.share_work(0, answer), {})
    local ok, err = pcall(pipeline.share_work, 20, function(i)
        if i == 13 then error("page 13 is bad", 0) end
        return i
    end, 4)
    T.eq({ ok, err }, { false, "page 13 is bad" })
end)

S.test("one edit rewrites one shard, and a damaged shard is parsed again", function()
    with_fixture(function(ctx)
        for i = 1, 12 do
            posix.write_file(posix.join(ctx.root, "knowledge/use/p" .. i .. ".html"),
                page("Page " .. i, "use", "use/index.html", { { "use/index.html", "Using" } }))
        end
        T.contains(ctx.ok(), "14 parsed")
        local dir = posix.join(ctx.root, "build/corpus/shards")
        local function shards()
            local out = {}
            for _, f in ipairs(posix.walk_files(dir)) do out[f.rel] = posix.read_file(f.path) end
            return out
        end
        local before = shards()
        ctx.edit("use/p3.html")
        T.contains(ctx.ok(), "1 parsed")
        local changed, holder = 0, nil
        for name, text in pairs(shards()) do
            if before[name] ~= text then changed, holder = changed + 1, name end
        end
        T.eq(changed, 1)

        local good = ctx.outputs()
        posix.write_file(posix.join(dir, holder), shards()[holder]:sub(1, -9))
        ctx.edit("use/p3.html", "Changed", "Changed twice")
        local out = ctx.ok()
        T.not_contains(out, "14 parsed")
        ctx.edit("use/p3.html", "Changed twice", "Changed")
        ctx.ok()
        T.eq(good, ctx.outputs())
        ctx.ok("build", false)
        T.eq(good, ctx.outputs())
    end)
end)

S.test("a remembered hash does not hide an edit with the same size and mtime", function()
    with_fixture(function(ctx)
        T.with_patch(pipeline, "RACY_SECONDS", 0, function()
            local p = posix.join(ctx.root, "knowledge/use/index.html")
            local _, first = pipeline.read_hashed(p)
            local st = posix.stat(p)
            ctx.edit("use/index.html", "Using summary", "Usage summary")
            local ts = ffi.new("struct timespec[2]")
            ts[0].tv_sec, ts[0].tv_nsec = st.atime_sec, st.atime_nsec
            ts[1].tv_sec, ts[1].tv_nsec = st.mtime_sec, st.mtime_nsec
            T.eq(ffi.C.utimensat(posix.AT_FDCWD, p, ts, 0), 0)
            T.eq(posix.stat(p).size, st.size)
            local text, second = pipeline.read_hashed(p)
            T.neq(first, second)
            T.eq(second, pipeline.digest(text))
        end)
    end)
end)

S.test("sync_tree writes only differences and leaves exactly the source files", function()
    local assemble = require("assemble-corpus")
    T.with_tempdir(function(tmp)
        local src, tpl, dst = posix.join(tmp, "src"), posix.join(tmp, "tpl"), posix.join(tmp, "dst")
        local function put(dir, rel, text)
            local p = posix.join(dir, rel)
            posix.makedirs(posix.dirname(p))
            assert(posix.write_file(p, text))
        end
        put(src, "a.html", "a")
        put(src, "d/b.html", "b")
        put(src, "revisions.json", "{}")
        put(tpl, "t.html", "t")
        local sources = { { dir = src, skip = { ["revisions.json"] = true } }, { dir = tpl, prefix = "templates/" } }
        T.eq({ assemble.sync_tree(dst, sources) }, { 3, 0 })
        T.eq({ assemble.sync_tree(dst, sources) }, { 0, 0 })

        put(dst, "a.html", "edited in place")
        put(dst, "old/gone.html", "stale")
        assert(posix.unlink(posix.join(dst, "d/b.html")))
        local outside = posix.join(tmp, "outside.html")
        put(tmp, "outside.html", "outside")
        assert(posix.symlink(outside, posix.join(dst, "d/b.html")))
        T.eq({ assemble.sync_tree(dst, sources) }, { 2, 2 })
        T.eq(posix.read_file(posix.join(dst, "a.html")), "a")
        T.is_false(posix.exists(posix.join(dst, "old")))
        T.is_false(posix.is_link(posix.join(dst, "d/b.html")))
        T.eq(posix.read_file(outside), "outside")
        T.eq(posix.stat(posix.join(dst, "a.html")).mtime_nsec, posix.stat(posix.join(src, "a.html")).mtime_nsec)
    end)
end)

S.test("history changes at same HEAD refresh page revisions", function()
    with_fixture(function(ctx)
        local function git(...)
            local argv = {
                "git", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
                "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                ...,
            }
            local res = proc.run(argv, { cwd = ctx.root, capture = true, timeout = 10 })
            T.eq(res.code, 0, res.stderr)
            return (res.stdout or ""):match("^%s*(.-)%s*$")
        end
        git("init", "-q")
        git("add", "knowledge")
        git("commit", "-qm", "Initial pages")
        ctx.edit("use/index.html")
        git("add", "knowledge/use/index.html")
        git("commit", "-qm", "Page edit")
        ctx.ok()
        local function revision()
            local entries = json.decode(posix.read_file(posix.join(ctx.root, "knowledge/index.json")))
            for i = 1, #entries do
                if entries[i].path == "use/index.html" then return entries[i].rev end
            end
            return nil
        end
        T.eq(revision(), 2)
        local head = git("rev-parse", "HEAD")
        posix.write_file(posix.join(ctx.root, ".git/info/grafts"), head .. "\n")
        ctx.ok()
        T.eq(git("rev-parse", "HEAD"), head)
        T.eq(revision(), 1)
    end)
end)

S.test("input change during processing retries then fails plainly", function()
    with_fixture(function(ctx)
        local coverage = pipeline.load_module("report-component-coverage")
        local snap = pipeline.snapshot(ctx.root, coverage)
        ctx.edit("use/index.html")
        T.raises(function()
            capture_io(function()
                pipeline.process(ctx.root, "build", {}, snap, ctx.reader)
            end)
        end, "UnstableInputs")

        local orig_sigs = pipeline.signatures
        local calls = 0
        local rc, _, err
        T.with_patch(pipeline, "signatures", function(knowledge)
            calls = calls + 1
            local s = orig_sigs(knowledge)
            -- Mutate on stability checks (even calls) so both attempts detect unstable inputs
            if calls % 2 == 0 then
                s["__mutated__"] = { calls, 0, 0 }
            end
            return s
        end, function()
            rc, _, err = ctx.run_pipeline()
        end)
        T.eq(rc, 1)
        T.contains(err, "kept changing")
    end)
end)

S.test("make corpus does not require compiler or pkg-config", function()
    with_fixture(function(ctx)
        posix.copy_file(posix.join(REPO, "Makefile"), posix.join(ctx.root, "Makefile"))
        posix.copy_file(posix.join(REPO, "tools/assemble-corpus.lua"), posix.join(ctx.root, "tools/assemble-corpus.lua"))
        local res = proc.run(
            { "make", "-s", "corpus", "CC=/missing-compiler", "PKG_CONFIG=/missing-pkg-config", "TAM_ALOT_SRC=" },
            { cwd = ctx.root, capture = true, timeout = 15, env = { MAKEFLAGS = "", MFLAGS = "" }, inherit_env = true }
        )
        T.eq(res.code, 0, (res.stdout or "") .. (res.stderr or ""))
        T.not_contains(res.stderr or "", "missing-pkg-config")
        T.is_false(posix.exists(posix.join(ctx.root, "build/tam")))
    end)
end)

S.test("missing rule sources fail without traceback", function()
    with_fixture(function(ctx)
        ctx.ok("check")
        assert(posix.unlink(posix.join(ctx.root, "src/render.c")))
        local rc, _, err = ctx.run_pipeline("check")
        T.eq(rc, 1)
        T.contains(err, "src/render.c")
    end)
end)

S.test("empty tldr directory is an input", function()
    with_fixture(function(ctx)
        ctx.ok()
        posix.makedirs(posix.join(ctx.root, "knowledge/tldr/pages"))
        ctx.ok()
        T.eq(posix.read_file(posix.join(ctx.root, "knowledge/tldr/index.tsv")), "name\tplatform\tsummary\n")
    end)
end)

S.test("missing alot directory fails plainly", function()
    with_fixture(function(ctx)
        local missing = posix.join(ctx.root, "no-such-alot")
        local res = proc.run(
            { (arg and arg[-1]) or "lua5.5", posix.join(ctx.root, "tools/assemble-corpus.lua"),
              "--alot", missing, "--output", posix.join(ctx.root, "build/out") },
            { cwd = ctx.root, capture = true, timeout = 60, env = { MAKEFLAGS = "", MFLAGS = "" }, inherit_env = true }
        )
        T.neq(res.code, 0)
        T.contains(res.stderr or "", "no-such-alot")
    end)
end)

S.test("missing and failing readers are actionable", function()
    with_fixture(function(ctx)
        with_env({ TAM_READER = posix.join(ctx.root, "missing") }, function()
            T.raises(function()
                pipeline.reader_path(ctx.root)
            end, "reader")
        end)
        posix.write_file(ctx.reader, "#!/bin/sh\nexit 1\n")
        local rc, _, err = ctx.run_pipeline("check")
        T.eq(rc, 1)
        T.contains(err, "reader produced no text")
    end)
end)

S.test("cross-volume links must be declared in the manifest", function()
    local assemble = dofile(posix.join(REPO, "tools/assemble-corpus.lua"))
    local page = '<p><a href="glossary/w/wayland.html">Wayland</a></p>'
    local declared = { ["glossary/w/wayland.html"] = "neutral-keep" }
    T.eq(assemble.project_page(page, {}, {}, declared, "desktop/index.html"), "<p>Wayland</p>")
    T.raises(function()
        assemble.project_page(page, {}, {}, { ["glossary/w/wayland.html"] = "remove-link" }, "desktop/index.html")
    end, "remove-link")
    T.raises(function()
        assemble.project_page(page, {}, {}, {}, "desktop/index.html")
    end, "undeclared cross-volume link")
end)

S.test("only-page check lints and renders only named page while updating indexes", function()
    with_fixture(function(ctx)
        -- Introduce a lint issue in index.html, while keeping use/index.html clean.
        local idx_path = posix.join(ctx.root, "knowledge/index.html")
        posix.write_file(idx_path, (posix.read_file(idx_path) or ""):gsub("</body>", "<p><a href=\"missing.html\">bad</a></p></body>"))
        -- Full check must fail on the broken link in index.html.
        local rc_full, _, err_full = ctx.run_pipeline("check", true)
        T.neq(rc_full, 0)
        T.contains(err_full, "missing.html")

        -- Dirty-only check targeting only use/index.html must succeed and render only 1 page.
        local rc_only, out_only, err_only
        with_env({ CORPUS_CACHE = "1" }, function()
            rc_only, out_only, err_only = capture_io(function()
                return pipeline.run(ctx.root, "check", ctx.reader, false, {
                    only = { ["use/index.html"] = true },
                })
            end)
        end)
        T.eq(rc_only, 0, err_only)
        T.contains(out_only, "1 rendered")
        T.ok(posix.is_file(posix.join(ctx.root, "knowledge/index.tsv")), "indexes still written")
    end)
end)

S.test("assemble-corpus reuses persistent cache across runs", function()
    with_fixture(function(ctx)
        posix.copy_file(posix.join(REPO, "tools/assemble-corpus.lua"), posix.join(ctx.root, "tools/assemble-corpus.lua"))
        local cache_dir = posix.join(ctx.root, "build/custom-cache")
        local out_dir = posix.join(ctx.root, "build/out")
        local argv = {
            (arg and arg[-1]) or "lua5.5", posix.join(ctx.root, "tools/assemble-corpus.lua"),
            "--cache-dir", cache_dir,
            "--output", out_dir,
        }
        local r1 = proc.run(argv, { cwd = ctx.root, capture = true, timeout = 30 })
        T.eq(r1.code, 0, (r1.stdout or "") .. (r1.stderr or ""))
        T.contains(r1.stdout or "", "2 parsed")
        T.ok(posix.is_file(posix.join(cache_dir, "state.json")), "persistent state.json created")

        local r2 = proc.run(argv, { cwd = ctx.root, capture = true, timeout = 30 })
        T.eq(r2.code, 0, (r2.stdout or "") .. (r2.stderr or ""))
        T.contains(r2.stdout or "", "0 parsed")
    end)
end)

if arg and arg[0] and arg[0]:match("test_corpus_pipeline%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
