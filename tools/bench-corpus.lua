#!/usr/bin/env luajit
-- Measure actual corpus commands in disposable fixtures; never edit authored pages.

local function script_dir()
    local src = debug.getinfo(1, "S").source
    local p = src and src:match("^@(.*)$")
    if p then
        return p:match("^(.*)/[^/]+$") or "."
    end
    if arg and arg[0] then
        return arg[0]:match("^(.*)/[^/]+$") or "."
    end
    return "."
end

local DIR = script_dir()
local LIB_PATH = DIR .. "/lib/?.lua"
local TOOLS_PATH = DIR .. "/?.lua"
if not package.path:find(LIB_PATH, 1, true) then
    package.path = LIB_PATH .. ";" .. package.path
end
if not package.path:find(TOOLS_PATH, 1, true) then
    package.path = TOOLS_PATH .. ";" .. package.path
end

local posix = require("posix")
local proc = require("proc")
local cli = require("cli")

local M = {}

local X_OK = 1

local function is_executable(path)
    return path ~= nil and posix.is_file(path) and posix.C.access(path, X_OK) == 0
end

local function which(cmd)
    if not cmd or cmd == "" then return nil end
    if cmd:find("/", 1, true) then
        return is_executable(cmd) and cmd or nil
    end
    local path_env = os.getenv("PATH") or "/usr/bin:/bin"
    for dir in path_env:gmatch("[^:]+") do
        local full = posix.join(dir, cmd)
        if is_executable(full) then
            return full
        end
    end
    return nil
end

function M.reader_path(root, requested)
    local ok_pipe, pipeline = pcall(require, "corpus_pipeline")
    if ok_pipe and type(pipeline) == "table" and type(pipeline.reader_path) == "function" then
        return pipeline.reader_path(root, requested)
    end
    local explicit = requested or os.getenv("TAM_READER")
    if explicit == "" then explicit = nil end
    local candidate = explicit
    if not candidate then
        local local_bin = posix.join(root, "build/tam")
        if is_executable(local_bin) then
            candidate = local_bin
        else
            candidate = which("tam")
        end
    end
    local found = candidate and which(candidate) or nil
    if not found then
        error("no executable reader; run make command separately, or set TAM_READER=/path/to/tam", 0)
    end
    return posix.realpath(found) or posix.abspath(found)
end

local function calc_median(times)
    local sorted = {}
    for i = 1, #times do sorted[i] = times[i] end
    table.sort(sorted)
    local n = #sorted
    if n == 0 then return 0 end
    if n % 2 == 1 then
        return sorted[(n + 1) / 2]
    end
    return (sorted[n / 2] + sorted[n / 2 + 1]) / 2
end

local function calc_max(times)
    local m = times[1] or 0
    for i = 2, #times do
        if times[i] > m then m = times[i] end
    end
    return m
end

local function round4(x)
    return math.floor(x * 10000 + 0.5) / 10000
end

local function append_file(path, text)
    local f, err = io.open(path, "ab")
    if not f then error("cannot open " .. path .. ": " .. tostring(err), 0) end
    f:write(text)
    f:close()
end

function M.benchmark(source, reader, repeats)
    repeats = repeats or 5
    local results = {}
    local temporary, mk_err = posix.mkdtemp("tam-corpus-bench-")
    if not temporary then
        error("mkdtemp failed: " .. tostring(mk_err), 0)
    end

    local ok, err = pcall(function()
        local root = posix.join(temporary, "tam")
        assert(posix.makedirs(root))
        local ignore_pycache = function(name) return name == "__pycache__" end
        for _, directory in ipairs({ "knowledge", "tools" }) do
            local cok, cerr = posix.copytree(
                posix.join(source, directory),
                posix.join(root, directory),
                ignore_pycache
            )
            if not cok then error("copytree " .. directory .. " failed: " .. tostring(cerr), 0) end
        end

        assert(posix.makedirs(posix.join(root, "src")))
        for _, name in ipairs({ "render.c", "tam.c", "install.c" }) do
            local cok, cerr = posix.copy_file(posix.join(source, "src", name), posix.join(root, "src", name))
            if not cok then error("copy src/" .. name .. " failed: " .. tostring(cerr), 0) end
        end
        if posix.is_file(posix.join(source, "src", "html_entities.inc")) then
            posix.copy_file(
                posix.join(source, "src", "html_entities.inc"),
                posix.join(root, "src", "html_entities.inc")
            )
        end

        assert(posix.makedirs(posix.join(root, "tests")))
        for _, name in ipairs({ "guide.sh", "guide.lua" }) do
            local sp = posix.join(source, "tests", name)
            if posix.is_file(sp) then
                posix.copy_file(sp, posix.join(root, "tests", name), true)
            end
        end
        assert(posix.copy_file(posix.join(source, "Makefile"), posix.join(root, "Makefile")))
        assert(posix.write_file(posix.join(root, ".gitignore"), "build/\n__pycache__/\nknowledge/.build_id\n"))

        -- A local fixture history permits real page and index follow-up commits.
        local env = posix.environ()
        env.TAM_READER = tostring(reader)
        env.CORPUS_CACHE = "1"
        env.MAKEFLAGS = ""
        env.MFLAGS = ""
        env.SKIP_COVERAGE_CHECK = "1"
        env.TAMLINUX_ROOT = posix.join(temporary, "product")
        env.GIT_CONFIG_NOSYSTEM = "1"
        env.GIT_CONFIG_GLOBAL = "/dev/null"
        env.GIT_AUTHOR_NAME = "Corpus benchmark"
        env.GIT_AUTHOR_EMAIL = "bench@example.invalid"
        env.GIT_COMMITTER_NAME = "Corpus benchmark"
        env.GIT_COMMITTER_EMAIL = "bench@example.invalid"

        local coverage = require("report-component-coverage")
        local product = coverage.resolve_tamlinux(source, nil)
        if product then
            local items = coverage.inventory(product)
            for i = 1, #items do
                local item = items[i]
                local p = posix.join(env.TAMLINUX_ROOT, item.source)
                if item.kind == "bindings" then
                    posix.makedirs(posix.dirname(p))
                    posix.write_file(p, "")
                else
                    posix.makedirs(p)
                end
            end
        end

        local function command(...)
            local argv = { ... }
            local start = posix.monotonic()
            local res = proc.run(argv, { cwd = root, env = env, capture = true, timeout = 60 })
            local seconds = posix.monotonic() - start
            if res.timed_out then
                error("command timed out: " .. table.concat(argv, " "), 0)
            end
            if res.code ~= 0 then
                error((res.stdout or "") .. (res.stderr or ""), 0)
            end
            return seconds
        end

        local function git(...)
            return command("git", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false", ...)
        end

        local function measure(name, fn)
            local times = {}
            for i = 0, repeats - 1 do
                times[#times + 1] = fn(i)
            end
            local med = calc_median(times)
            local slow = calc_max(times)
            results[name] = { median = round4(med), slowest = round4(slow), runs = repeats }
            io.stdout:write(string.format("%-36s median %.3fs; slowest %.3fs\n", name, med, slow))
            io.stdout:flush()
        end

        git("init", "-q", "-b", "dev")
        git("add", "--", ".gitignore", "Makefile", "tools", "src", "tests", "knowledge")
        git("commit", "-qm", "Fixture baseline")

        local walked = posix.walk_files(posix.join(root, "knowledge"))
        local pages = {}
        for i = 1, #walked do
            if walked[i].path:sub(-5) == ".html" then
                pages[#pages + 1] = walked[i].path
            end
        end
        table.sort(pages)
        io.stdout:write(string.format(
            "Corpus benchmark: %d HTML pages; %d repetitions; temporary fixture history.\n",
            #pages, repeats
        ))
        io.stdout:flush()

        local function cold()
            posix.rmtree(posix.join(root, "build/corpus"))
            return command("make", "-s", "corpus-check")
        end
        measure("Cold build and content checks", cold)
        measure("Unchanged build", function() return command("make", "-s", "corpus") end)

        local function changed(count, i)
            for j = 1, count do
                append_file(pages[j], string.format("\n<!-- corpus benchmark %d:%d -->\n", count, i))
            end
            return command("make", "-s", "corpus-check")
        end
        measure("One edited page and checks", function(i) return changed(math.min(1, #pages), i) end)
        measure("100 edited pages and checks", function(i) return changed(math.min(100, #pages), i) end)
        measure("All edited pages and checks", function(i) return changed(#pages, i) end)

        local function finish(i)
            local limit = math.min(100, #pages)
            for j = 1, limit do
                append_file(pages[j], string.format("\n<!-- finish batch %d -->\n", i))
            end
            local start = posix.monotonic()
            command("make", "-s", "corpus-check")
            git("add", "--", "knowledge")
            git("commit", "-qm", "Edited corpus batch")
            command("make", "-s", "corpus")
            git("add", "--", "knowledge")
            git("commit", "-qm", "Refresh corpus metadata")
            command("make", "-s", "corpus-identity")
            command("make", "-s", "install-corpus", "DESTDIR=" .. posix.join(temporary, "stage"), "PREFIX=/usr")
            return posix.monotonic() - start
        end
        measure("Batch check/commits/staged install", finish)
    end)

    posix.rmtree(temporary)
    if not ok then
        error(err, 0)
    end
    return results
end

local function print_usage(stream)
    stream:write(
        "usage: bench-corpus.lua [-h] [--reader READER] [--repeat REPEAT]\n\n" ..
        "Measure actual corpus commands in disposable fixtures; never edit authored pages.\n"
    )
end

function M.main(argv)
    local ok_cli, opts = pcall(cli.parse, argv or {}, {
        flags = { help = true },
        options = { reader = true, ["repeat"] = true },
        shorts = { h = "help" },
    })
    if not ok_cli then
        io.stderr:write("bench-corpus: " .. tostring(opts) .. "\n")
        return 2
    end
    if opts.help then
        print_usage(io.stdout)
        return 0
    end
    local repeats = 5
    if opts["repeat"] ~= nil then
        repeats = tonumber(opts["repeat"])
        if not repeats or math.floor(repeats) ~= repeats or repeats < 1 then
            io.stderr:write("bench-corpus: --repeat must be positive\n")
            return 2
        end
    end

    local root = posix.dirname(posix.abspath(DIR))
    local ok, results = pcall(function()
        local reader = M.reader_path(root, opts.reader)
        return M.benchmark(root, reader, repeats)
    end)
    if not ok then
        io.stderr:write("bench-corpus: " .. tostring(results) .. "\n")
        return 1
    end

    io.stdout:write("Finishing measurement excludes interactive prompts, claims, version editing, repository checks and network.\n")
    local targets = {
        { "Cold build and content checks", 3 },
        { "Unchanged build", 0.25 },
        { "One edited page and checks", 1 },
        { "100 edited pages and checks", 2 },
    }
    local missed = {}
    for i = 1, #targets do
        local name, target = targets[i][1], targets[i][2]
        if results[name] and results[name].median > target then
            missed[#missed + 1] = name
        end
    end
    io.stdout:write("Performance targets: " .. (#missed > 0 and ("OPEN: " .. table.concat(missed, ", ")) or "all met") .. "\n")
    return #missed > 0 and 1 or 0
end

local is_main = arg and arg[0] and arg[0]:match("bench%-corpus%.lua$")
if is_main then
    local argv = {}
    for i = 1, #arg do argv[i] = arg[i] end
    os.exit(M.main(argv))
end

return M
