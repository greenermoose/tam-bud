-- Discovery behavior against tiny independent indexes, never live page wording.
local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/../tools/lib/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local proc = require("tam.proc")
local json = require("tam.json")
local T = require("test")

local REPO = assert(posix.realpath(script_dir .. "/.."))

local S = T.suite("test_library_discovery")

local function split_lines(s)
    local out = {}
    if not s or s == "" then return out end
    local pos = 1
    local len = #s
    while pos <= len do
        local nl = s:find("\n", pos, true)
        if not nl then
            local line = s:sub(pos)
            if line:sub(-1) == "\r" then line = line:sub(1, -2) end
            out[#out + 1] = line
            break
        end
        local line = s:sub(pos, nl - 1)
        if line:sub(-1) == "\r" then line = line:sub(1, -2) end
        out[#out + 1] = line
        pos = nl + 1
    end
    return out
end

local function index_of(haystack, needle)
    local idx = haystack:find(needle, 1, true)
    T.ok(idx ~= nil, string.format("expected %q to contain %q", haystack, needle))
    return idx
end

local function with_library(fn)
    T.with_tempdir(function(root)
        assert(posix.write_file(root .. "/index.html", "<html><body><h1>Fixture library</h1></body></html>"))
        local rows = {}
        local kinds = {}
        local parents = {}

        local lib = { root = root }

        function lib.add(topic, path, title, keywords, kind, track, parent, level)
            track = track ~= nil and track or "security"
            parent = parent ~= nil and parent or "index.html"
            level = level ~= nil and level or ""
            rows[#rows + 1] = {
                topic, path, title, "Read about " .. title, keywords,
                level, track, "", "1", "2026-11-14 12:00",
            }
            kinds[#kinds + 1] = path .. "\t" .. kind
            parents[#parents + 1] = path .. "\t" .. parent
        end

        function lib.save()
            local row_lines = { "topic\tpath\ttitle\tsummary\tkeywords\tlevel\ttrack\tprereqs\trev\tupdated\n" }
            for i = 1, #rows do
                row_lines[#row_lines + 1] = table.concat(rows[i], "\t") .. "\n"
            end
            assert(posix.write_file(root .. "/index.tsv", table.concat(row_lines)))
            assert(posix.write_file(root .. "/index.kinds.tsv", "path\tkind\n" .. table.concat(kinds, "\n") .. "\n"))
            assert(posix.write_file(root .. "/index.parents.tsv", "path\tparent\n" .. table.concat(parents, "\n") .. "\n"))
        end

        function lib.run_tam(...)
            lib.save()
            local argv = { REPO .. "/build/tam", ... }
            local r = proc.run(argv, {
                env = { TAM_KNOWLEDGE_DIR = root },
                inherit_env = true,
                capture = true,
                timeout = 10,
            })
            T.eq(r.code, 0, r.stderr)
            return r.stdout
        end

        fn(lib)
    end)
end

S.test("test_all_matches_ranked_and_each_purpose_visible", function()
    with_library(function(lib)
        for n = 0, 89 do
            lib.add("term-" .. n, "glossary/x/t" .. n .. ".html", "Term " .. n, "shared", "glossary")
        end
        lib.add("late-task", "security/task.html", "Shared task", "shared", "how-to")
        lib.add("shared", "security/explanation.html", "Shared explanation", "shared", "explanation")
        lib.add("course", "paths/course.html", "Shared course", "shared", "path", "paths")
        local result = lib.run_tam("show", "tam:search?query=shared", "--pipe")
        local expected = {
            "Definitions", "Practical guidance", "Shared task",
            "Explanations and reference", "Shared explanation",
            "Learning paths", "Shared course", "More matches",
        }
        for i = 1, #expected do
            T.contains(result, expected[i])
        end
        local ranked = json.decode(lib.run_tam("search", "--json", "shared"))
        T.contains(json.encode(ranked), "security/explanation.html")
    end)
end)

S.test("test_kind_metadata_classifies_definition_outside_old_directory", function()
    with_library(function(lib)
        lib.add("ssh", "terms/ssh.html", "SSH meaning", "secure shell, ssh", "glossary")
        lib.add("connect", "security/connect.html", "Connect to another computer", "secure shell, ssh", "how-to")
        local out = lib.run_tam("show", "tam:search?query=secure%20shell", "--pipe")
        T.ok(index_of(out, "Definitions") < index_of(out, "SSH meaning"))
        T.contains(out, "Practical guidance")
        T.contains(out, "Connect to another computer")
    end)
end)

S.test("test_missing_query_and_legacy_corpus", function()
    with_library(function(lib)
        lib.add("glossary-bus", "learn/glossary/bus.html", "Bus meaning", "bus", "glossary", "learn")
        lib.save()
        assert(posix.unlink(lib.root .. "/index.kinds.tsv"))
        local out = proc.run({ REPO .. "/build/tam", "show", "tam:search?query=bus", "--pipe" }, {
            env = { TAM_KNOWLEDGE_DIR = lib.root },
            inherit_env = true,
            capture = true,
            check = true,
        }).stdout
        T.contains(out, "Definitions")
        out = lib.run_tam("show", "tam:search?query=unfindablezz", "--pipe")
        T.contains(out, "No Guide pages matched")
        T.contains(out, "Search again")
    end)
end)

S.test("test_hub_browser_is_not_a_flat_term_catalog", function()
    with_library(function(lib)
        lib.add("security", "security/index.html", "Security", "security", "hub")
        lib.add("networking", "networking/index.html", "Networking", "networking", "hub", "networking")
        lib.add("systems", "systems/index.html", "Systems and administration", "systems", "hub", "systems")
        lib.add("word", "glossary/w/word.html", "Word", "word", "glossary", "glossary", "glossary/index.html")
        local out = lib.run_tam("show", "tam:hubs", "--pipe")
        T.contains(out, "Browse hubs")
        T.not_contains(out, "Subject Hubs in Your Tamlinux User Guide")
        T.contains(out, "Hubs are the subject homes")
        T.contains(out, "Using your system")
        T.contains(out, "Understanding computing")
        T.not_contains(out, "Choose a subject")
        T.contains(out, "Security")
        T.ok(index_of(out, "Systems and administration") < index_of(out, "Networking"))
        T.ok(index_of(out, "Networking") < index_of(out, "Security"))
        T.not_contains(out, "Word")
        T.contains(out, "All pages A")
        out = lib.run_tam("explain", "--pipe")
        T.contains(out, "Search for a word")
        T.not_contains(out, "Keyword Index")
    end)
end)

S.test("test_topics_and_explain_topics_share_one_catalog", function()
    with_library(function(lib)
        lib.add("word", "glossary/w/word.html", "Word", "word", "glossary")
        lib.add("connect", "security/connect.html", "Connect", "connect", "how-to")
        local shown = lib.run_tam("show", "tam:topics", "--pipe")
        local slugs = split_lines(lib.run_tam("explain", "topics", "--terse"))
        T.contains(slugs, "word")
        T.contains(slugs, "connect")
        for i = 1, #slugs do
            T.contains(shown, slugs[i])
        end
        T.contains(shown, "Covers")
        T.contains(shown, "Showing all text")
        T.not_contains(shown, "Topics A to Z")
        T.not_contains(shown, "Every topic tam can explain")
        T.not_contains(shown, "Browse hubs")
    end)
end)

S.test("test_catalog_lists_all_pages_alphabetically", function()
    with_library(function(lib)
        lib.add("security", "security/index.html", "Security", "security", "hub")
        lib.add("networking", "networking/index.html", "Networking", "networking", "hub")
        lib.add("word", "glossary/w/word.html", "Word", "word", "glossary", "glossary", "glossary/index.html")
        local out = lib.run_tam("show", "tam:catalog", "--pipe")
        T.contains(out, "Guide > Catalog")
        T.contains(out, "All Pages A to Z")
        T.contains(out, "Page")
        T.contains(out, "Subject Matter")
        T.not_contains(out, "Every topic tam can explain")
        T.ok(index_of(out, "Networking") < index_of(out, "Security"))
        T.ok(index_of(out, "Security") < index_of(out, "Word"))
    end)
end)

S.test("test_catalog_level_option", function()
    with_library(function(lib)
        lib.add("security", "security/index.html", "Security", "security", "hub", "", "index.html", "novice")
        local out_flag = lib.run_tam("show", "--pipe", "--level", "expert", "tam:catalog")
        local out_param = lib.run_tam("show", "--pipe", "tam:catalog?level=expert")
        T.eq(out_flag, out_param)
        T.contains(out_flag, "All Pages A to Z (expert)")
        T.contains(out_flag, "?level=expert")
        local explicit = lib.run_tam("show", "--pipe", "--level", "novice", "tam:catalog?level=expert")
        T.contains(explicit, "All Pages A to Z (expert)")
    end)
end)

if arg and arg[0] and arg[0]:match("test_library_discovery%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
