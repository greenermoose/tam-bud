-- Build a cultivar from committed local Git revisions.
local ffi = require("ffi")
local fs = require("tam.posix")
local json = require("tam.json")
local proc = require("tam.proc")
local sha256 = require("tam.sha256")
local components_file = require("tam_grow.components")
local files = require("tam_grow.files")
local layout = require("tam_grow.layout")
local manifest = require("tam_grow.manifest")
local preflight = require("tam_grow.preflight")
local source = require("tam_grow.source_snapshot")

local M = {}
local C = ffi.C
local components = {
    "libtam", "tam-moon", "tam-bud", "tam-alot", "tam-stem", "tam-edit", "tam-grid",
    "tam-last", "tam-clam", "tam-pane", "tam-view", "tam-knox", "tam-hide",
    "tam-keys", "tam-atom", "tam-clif", "tam-twig", "tam-dump", "tam-file", "tam-ring", "tam-math",
    "tam-balm", "tam-lets", "tam-glot", "tam-taos",
}
M.components = components
-- Cultivars from before a component was added do not pin it.
local optional_components = { ["tam-moon"] = true, ["tam-balm"] = true, ["tam-lets"] = true,
    ["tam-glot"] = true, ["tam-taos"] = true }
M.optional_components = optional_components
local allowed_components = {}
for _, name in ipairs(components) do allowed_components[name] = true end

M.environment = {
    PATH = "/usr/bin:/bin", LC_ALL = "C.UTF-8",
    PKG_CONFIG_LIBDIR = "/usr/lib64/pkgconfig:/usr/lib/pkgconfig:/usr/share/pkgconfig", GIT_NO_LAZY_FETCH = "1",
}
local cache_schema = "v5"
local directory_mode = tonumber("755", 8)
local data_mode = tonumber("644", 8)

local function trim(text)
    return (text:match("^%s*(.-)%s*$"))
end

local function invoke_git(repo, ...)
    local argv = { "/usr/bin/git", "-C", repo }
    for _, value in ipairs({ ... }) do
        assert(not value:find("%z"), "Invalid Git argument")
        argv[#argv + 1] = value
    end
    return proc.run(argv, { env = M.environment, capture = true })
end

local function git(repo, ...)
    local result = invoke_git(repo, ...)
    assert(result.code == 0, result.stderr)
    return result.stdout
end

local function git_text(repo, ref, path)
    local result = invoke_git(repo, "show", "--end-of-options", ref .. ":" .. path)
    if result.code == 0 then return trim(result.stdout) end
end

local function commit_ref(repo, ref, required)
    local result = invoke_git(repo, "rev-parse", "--verify", "--quiet", "--end-of-options", ref .. "^{commit}")
    if result.code == 0 then return trim(result.stdout) end
    if required then error("Invalid cultivar revision: " .. ref, 0) end
end

function M.cultivar_repo_path(repos, explicit)
    if not explicit then return fs.join(fs.realpath(repos) or fs.abspath(repos), "tamlinux") end
    return fs.realpath(explicit) or fs.abspath(explicit)
end

function M.resolve_cultivar_ref(repo, cultivar, ref)
    ref = ref or "HEAD"
    local function selected(commit)
        manifest.require_supported(git_text(repo, commit, "VERSION"))
        return commit
    end
    if not cultivar or cultivar == "" then return selected(commit_ref(repo, ref, true)) end
    local wanted = trim(cultivar)
    assert(wanted ~= "", "cultivar name or version must not be empty")
    for _, candidate in ipairs({ "refs/tags/" .. wanted, "refs/tags/v" .. wanted, wanted }) do
        local commit = commit_ref(repo, candidate)
        if commit then return selected(commit) end
    end

    local available = {}
    local function matches(candidate)
        local version = git_text(repo, candidate, "VERSION") or ""
        if not manifest.supported(version) then return false end
        local name = git_text(repo, candidate, "CULTIVAR") or ""
        if version ~= "" or name ~= "" then available[trim(name .. " " .. version)] = true end
        return version == wanted or version:sub(1, #wanted + 1) == wanted .. "."
            or name:lower() == wanted:lower()
    end

    local head = commit_ref(repo, ref, true)
    if matches(head) then return head end
    for tag in git(repo, "tag", "--sort=-v:refname"):gmatch("[^\n]+") do
        local cleaned = trim(tag)
        if cleaned ~= "" and not cleaned:find("/", 1, true) and matches(cleaned) then
            return commit_ref(repo, "refs/tags/" .. cleaned, true)
        end
    end
    local keys = {}
    for name in pairs(available) do keys[#keys + 1] = name end
    table.sort(keys)
    error(("unknown cultivar '%s' in %s (available: %s)")
        :format(wanted, repo, #keys > 0 and table.concat(keys, ", ", 1, math.min(#keys, 8)) or "none"), 0)
end

local function component_checkout(repos, name)
    return fs.join(repos, name)
end

function M.locked_components(repo, product)
    local pins = {}
    for raw in git(repo, "show", "--end-of-options", product .. ":components.lock"):gmatch("[^\n]+") do
        local line = trim(raw)
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local name, revision = line:match("^(%S+)%s+(%S+)$")
            assert(allowed_components[name] and not pins[name]
                and #revision == 40 and revision:match("^[a-f0-9]+$"), "invalid component pin: " .. line)
            pins[name] = revision
        end
    end
    return pins
end

function M.revisions(repos, explicit, ref, cultivar, opts)
    opts = opts or {}
    local repo = M.cultivar_repo_path(repos, explicit)
    assert(fs.exists(fs.join(repo, ".git")), "tamlinux: local cultivar repository required in " .. repo)
    local product = M.resolve_cultivar_ref(repo, cultivar, ref)
    local pins = M.locked_components(repo, product)
    local skip_alot = opts.essential_only and not fs.exists(fs.join(component_checkout(repos, "tam-alot"), ".git"))
    for _, component in ipairs(components) do
        local name = component
        local skip_optional = optional_components[name] and not pins[name]
        if not (skip_alot and name == "tam-alot") and not skip_optional then
            local checkout = component_checkout(repos, name)
            assert(pins[name] and fs.exists(fs.join(checkout, ".git")),
                name .. ": local clone and locked commit required in " .. repos)
            local probe = invoke_git(checkout, "cat-file", "-e", pins[name] .. "^{commit}")
            assert(probe.code == 0, ("%s: fetch locked commit %s into the local clone"):format(name, pins[name]))
        end
    end
    local bud = json.decode(git(fs.join(repos, "tam-bud"), "show", pins["tam-bud"] .. ":source-build.json"))
    if not skip_alot then
        assert(bud.tam_alot_revision == pins["tam-alot"], "tam-alot lock must match tam-bud/source-build.json")
    else
        pins["tam-alot"] = nil
    end
    pins.tamlinux = product
    return pins
end

local function source_columns(value)
    local n = 0
    for _ in value:gmatch("[^\128-\191]") do n = n + 1 end
    return n
end

local function wrap_line(line, width)
    local out, rendered = {}, ""
    local indent = line:sub(1, 2) == "- " and "  " or ""
    for word in line:gmatch("%S+") do
        local separator = trim(rendered) == "" and "" or " "
        if separator ~= "" and source_columns(rendered .. separator .. word) > width then
            out[#out + 1] = rendered
            rendered = indent .. word
        else
            rendered = rendered .. separator .. word
        end
    end
    out[#out + 1] = rendered
    return table.concat(out, "\n")
end

function M.render_version_notes(changelog, version)
    local heading = "\n## "
    local start = changelog:find(heading, 1, true)
    while start do
        local text = start + #heading
        local newline = changelog:find("\n", text, true)
        local following = changelog:find(heading, text, true)
        local title = changelog:sub(text, newline and newline - 1 or #changelog):match("^([^ ]*)")
        if title:gsub("^%[", ""):gsub("%]$", "") == version then
            local body = trim(newline and changelog:sub(newline + 1, following and following - 1 or #changelog) or "")
            assert(body ~= "", ("CHANGELOG.md section '## [%s]' is empty"):format(version))
            local out = { "Tamlinux " .. version .. " version notes", "" }
            for raw in (body .. "\n"):gmatch("(.-)\n") do out[#out + 1] = wrap_line(raw, 72) end
            return table.concat(out, "\n") .. "\n"
        end
        start = following
    end
    error(("CHANGELOG.md has no '## [%s]' section"):format(version), 0)
end

-- The notes of every version, by version. text stands in for this version's
-- own file when the commit does not have it yet.
function M.release_notes(repo, product, version, text)
    local out = { [version] = text }
    for path in git(repo, "ls-tree", "--name-only", product, "notes/"):gmatch("[^\n]+") do
        local release = path:match("^notes/tamlinux%-(%d+%.%d+%.%d+)%.txt$")
        if release then out[release] = git(repo, "show", product .. ":" .. path) end
    end
    return out
end

function M.cache_key(...)
    return sha256.hex(table.concat({ ... }, "\0")):sub(1, 16)
end

local function prune_cache(directory)
    local entries = {}
    for _, name in ipairs(assert(fs.listdir(directory))) do
        local path = fs.join(directory, name)
        local info = fs.lstat(path)
        if name:sub(1, 1) ~= "." and info and info.is_dir then
            entries[#entries + 1] = { path = path, info = info }
        end
    end
    table.sort(entries, function(a, b)
        if a.info.mtime_sec == b.info.mtime_sec then return a.info.mtime_nsec > b.info.mtime_nsec end
        return a.info.mtime_sec > b.info.mtime_sec
    end)
    for i = 3, #entries do fs.rmtree(entries[i].path) end
end

local function with_tempdir(directory, prefix, fn)
    local temporary = assert(fs.mkdtemp(prefix, directory))
    local ok, result = pcall(fn, temporary)
    fs.rmtree(temporary)
    if not ok then error(result, 0) end
    return result
end

local function cache_entry(root, component, key)
    local directory = fs.join(root, component)
    assert(fs.makedirs(directory))
    local target = fs.join(directory, key)
    return directory, target, fs.is_dir(target) and not fs.is_link(target)
end

local function publish(output, target)
    local moved, message = fs.rename(output, target)
    assert(moved or (fs.is_dir(target) and not fs.is_link(target)), message)
end

local function mark_used(directory, target)
    assert(C.utimensat(fs.AT_FDCWD, target, nil, 0) == 0, fs.strerror())
    prune_cache(directory)
end

function M.ensure_cached(root, component, key, builder)
    local directory, target, hit = cache_entry(root, component, key)
    if not hit then
        with_tempdir(directory, ".tmp-", function(temporary)
            local output = builder(temporary, target)
            -- A later grow trusts this name, so the files must be on the disk
            -- first: after a power cut the name could outlive their contents.
            files.sync_filesystem(directory)
            publish(output, target)
        end)
    end
    mark_used(directory, target)
    return target, hit
end

-- Build several independent components together. Each item has a name, a key,
-- prepare(temporary), which returns the command to run, and
-- finish(temporary), which returns the finished tree. run(jobs) runs every
-- job's command and creates job.done for each that succeeds. Components that
-- succeeded are kept for the next grow even when another one fails.
function M.ensure_batch(root, items, run)
    assert(fs.makedirs(root))
    return fs.with_flock(fs.join(root, ".batch.lock"), function()
        -- An interrupted build leaves its directory behind. The lock shows
        -- that no other build is using it.
        for _, name in ipairs(assert(fs.listdir(root))) do
            if name:match("^%.batch%-") then assert(fs.rmtree(fs.join(root, name))) end
        end
        local results, failed = {}, {}
        with_tempdir(root, ".batch-", function(batch)
            local jobs = {}
            for i, item in ipairs(items) do
                local directory, target, hit = cache_entry(root, item.name, item.key)
                results[i] = { name = item.name, directory = directory, path = target, hit = hit }
                if not hit then
                    local temporary = fs.join(batch, item.name)
                    assert(fs.mkdir(temporary))
                    jobs[#jobs + 1] = { name = item.name, item = item, target = target, temporary = temporary,
                        done = fs.join(temporary, ".done"), command = item.prepare(temporary) }
                end
            end
            if #jobs == 0 then return end
            run(jobs, batch)
            local ready = {}
            for _, job in ipairs(jobs) do
                if fs.is_file(job.done) then
                    ready[#ready + 1] = { job.item.finish(job.temporary), job.target }
                else
                    failed[#failed + 1] = job.name
                end
            end
            -- As in ensure_cached, contents reach the disk before any name.
            files.sync_filesystem(root)
            for _, entry in ipairs(ready) do publish(entry[1], entry[2]) end
        end)
        if #failed > 0 then error("these components did not build: " .. table.concat(failed, ", "), 0) end
        for _, result in ipairs(results) do mark_used(result.directory, result.path) end
        return results
    end)
end

local function shell_quote(text)
    return "'" .. text:gsub("'", "'\\''") .. "'"
end

-- One Make runs every component's Make, so they all share its job limit.
-- Output is held until a component ends, so that lines do not mix. A failed
-- component does not stop the others; its missing done file shows it.
function M.run_together(jobs, directory, limit)
    local names, rules = {}, {}
    for i, job in ipairs(jobs) do
        local words = { "/usr/bin/env", "-i" }
        local keys = {}
        for key in pairs(job.command.env) do keys[#keys + 1] = key end
        table.sort(keys)
        for _, key in ipairs(keys) do words[#words + 1] = shell_quote(key .. "=" .. job.command.env[key]) end
        words[#words + 1] = "\0"
        for _, item in ipairs(job.command.argv) do words[#words + 1] = shell_quote(item) end
        local line = table.concat(words, " ")
        assert(not line:find("\n", 1, true), "invalid build argument for " .. job.name)
        line = line:gsub("%$", "$$"):gsub("\0", function() return 'MAKEFLAGS="$$MAKEFLAGS"' end)
        names[i] = job.name
        rules[i] = ("%s:\n\t+@%s && : > %s || echo '%s did not build.'\n"):format(job.name, line,
            (shell_quote(job.done):gsub("%$", "$$")), job.name)
    end
    local all = table.concat(names, " ")
    local makefile = fs.join(directory, "Makefile")
    assert(fs.atomic_write(makefile, (".PHONY: all %s\nall: %s\n%s"):format(all, all, table.concat(rules)), data_mode))
    io.write(("Building %d components with %d shared jobs: %s\n"):format(#jobs, limit, table.concat(names, ", ")))
    io.flush()
    proc.run({ "/usr/bin/make", "--no-print-directory", "-Orecurse", "-j" .. limit, "-f", makefile, "all" },
        { env = M.environment })
end

function M.clone_tree(source_dir, destination, owners, component, prefix)
    assert(fs.makedirs(destination))
    for _, name in ipairs(assert(fs.listdir(source_dir))) do
        local origin, target = fs.join(source_dir, name), fs.join(destination, name)
        local info = assert(fs.lstat(origin))
        local old = fs.lstat(target)
        if info.is_dir then
            assert(not old or old.is_dir, "component staging collision at " .. target)
            M.clone_tree(origin, target, owners, component, owners and fs.join(prefix, name))
            assert(fs.chmod(target, directory_mode))
        else
            assert(not old, "component staging collision at " .. target)
            assert(info.is_file, "unexpected non-regular file in cache: " .. origin)
            files.copy(origin, target, info.perm, { sync = false, direct = true })
            if owners then owners[fs.join(prefix, name)] = component end
        end
    end
end

local function write(path, bytes, mode)
    assert(fs.atomic_write(path, bytes, mode or data_mode))
end

local function move_desktop(destination, name)
    local filename = name .. ".desktop"
    local entry = fs.join(destination, manifest.payload_current, "share/applications", filename)
    if fs.is_file(entry) then
        local installed = fs.join(destination, "usr/share/applications/tamlinux", filename)
        -- Exec keeps the plain name, so a copy in ~/.local/bin comes first.
        write(installed, assert(fs.read_file(entry)))
        assert(fs.unlink(entry))
    end
end

function M.cache_dir(work, stock)
    if stock and stock ~= "arch-systemd" then
        return fs.join(work, "cache", stock)
    end
    return fs.join(work, "cache")
end

local function read_mem_mib()
    if not fs.is_file("/proc/meminfo") then return nil end
    local ok, raw = pcall(fs.read_file, "/proc/meminfo")
    if not ok or not raw then return nil end
    local kb = raw:match("MemTotal:%s+(%d+)%s+kB")
    if kb then return math.floor(tonumber(kb) / 1024) end
    return nil
end

function M.resolve_jobs(requested, cpu_count, mem_mib)
    if requested ~= nil then
        local num = tonumber(requested)
        if not num or num ~= num or num == math.huge or num == -math.huge
            or math.floor(num) ~= num or num < 1 then
            error("invalid --jobs value (expected positive integer): " .. tostring(requested), 0)
        end
        return math.floor(num)
    end
    local jobs = math.max(1, math.floor(tonumber(cpu_count) or fs.cpu_count() or 1))
    if mem_mib and mem_mib <= 2560 and jobs > 2 then
        return 2
    end
    return jobs
end

function M.check_keyboard_archives(library)
    for _, name in ipairs({ "libtam-actions.a", "libtam-keymap.a" }) do
        assert(fs.is_file(fs.join(library, "lib", name)),
            "Grow: stage " .. name .. " from libtam before building keyboard programs")
    end
end

function M.check_keyboard_programs(bin)
    for _, name in ipairs({ "tam-macro", "tam-input" }) do
        local path = fs.join(bin, name)
        local result = proc.run({ "/usr/bin/readelf", "-dW", path }, { env = M.environment, capture = true })
        assert(result.code == 0, "Grow: cannot inspect " .. path .. ": " .. result.stderr)
        assert(not result.stdout:match("%(NEEDED%)[^\n]*%[libxkbcommon%.so"),
            "Grow: " .. name .. " must not link to libxkbcommon")
    end
end

function M.build(repos, work, grow_dir, explicit, ref, selected, opts)
    opts = opts or {}
    assert(C.geteuid() ~= 0, "run build as your regular user")
    repos = assert(fs.realpath(repos))
    local repo = M.cultivar_repo_path(repos, explicit)
    local pins = M.revisions(repos, repo, ref, selected, opts)
    local stock = preflight.detect_rootstock("/")
    local problems = preflight.build_problems(M.environment, stock)
    assert(#problems == 0, "missing build prerequisites:\n  " .. table.concat(problems, "\n  "))
    local version = assert(git_text(repo, pins.tamlinux, "VERSION"))
    manifest.require_supported(version)
    local cultivar = assert(git_text(repo, pins.tamlinux, "CULTIVAR"))
    local changelog = git(repo, "show", pins.tamlinux .. ":CHANGELOG.md")
    local notes = M.render_version_notes(changelog, version)
    local versions = {}
    for name, revision in pairs(pins) do
        if name ~= "tamlinux" then
            versions[name] = git_text(component_checkout(repos, name), revision, "VERSION")
        end
    end
    local component_list = components_file.encode(components_file.document(version, versions,
        M.release_notes(repo, pins.tamlinux, version, notes)))
    local arch = trim(proc.run({ "/bin/uname", "-m" }, { capture = true, check = true }).stdout)
    -- Rebuilding a historical delivery must still use its original recipe.
    local compact = stock == "arch-systemd" and invoke_git(fs.join(repos, "tam-bud"),
        "cat-file", "-e", pins["tam-bud"] .. ":grow/lua/tam_grow/footprint.lua").code == 0
    if compact then arch = arch .. "-gc-zstd-v1" end
    if stock == "alpine-openrc" or stock == "void-runit" or stock == "gentoo-openrc" then arch = arch .. "-" .. stock end
    assert(fs.makedirs(work))
    work = assert(fs.realpath(work))
    local cache = M.cache_dir(work, stock)
    local job_limit = M.resolve_jobs(opts.jobs, fs.cpu_count(), read_mem_mib())
    local hits, built, trees = {}, {}, {}

    local function record(name, key, builder)
        local tree, hit = M.ensure_cached(cache, name, key, builder)
        local list = hit and hits or built
        list[#list + 1] = name
        return tree
    end

    local moon_tree
    local payload = manifest.payload_current
    local prefix = "PREFIX=/" .. payload

    local function make_command(src, build_root, library, ...)
        local env = {}
        for key, value in pairs(M.environment) do env[key] = value end
        env.HOME = fs.join(build_root, "home")
        env.GIT_CEILING_DIRECTORIES = build_root
        assert(fs.makedirs(env.HOME))
        if library then
            env.PKG_CONFIG_PATH = fs.join(library, "lib/pkgconfig")
            env.LUA_PATH = fs.join(repos, "libtam/lua/?.lua") .. ";"
                .. fs.join(library, "share/tamlinux/lua/?.lua") .. ";;"
        end
        if moon_tree then
            env.LUA_CPATH_5_5 = fs.join(moon_tree, "usr/lib/lua/5.5/?.so") .. ";;"
            env.PATH = fs.join(moon_tree, payload, "bin") .. ":" .. env.PATH
        end
        local argv = { "/usr/bin/make", "-C", src }
        if compact then
            argv[#argv + 1] = "CC=cc -ffunction-sections -fdata-sections -Wl,--gc-sections,--compress-debug-sections=zstd"
        end
        if stock == "alpine-openrc" or stock == "void-runit" or stock == "gentoo-openrc" then argv[#argv + 1] = "LUA=lua5.5" end
        if not moon_tree then
            -- The Make timer needs tam-moon's ffi and bit modules. Components
            -- built before tam-moon is staged (tam-moon itself and
            -- every component of an older cultivar) run their untimed fallback.
            argv[#argv + 1] = "MAKE_TIMER="
        end
        for _, item in ipairs({ ... }) do argv[#argv + 1] = item end
        return { argv = argv, env = env }
    end

    local function run_alone(command)
        table.insert(command.argv, 2, "-j" .. job_limit)
        proc.run(command.argv, { env = command.env, check = true })
    end

    local function run_make(...) run_alone(make_command(...)) end

    local function from_source(name, temporary)
        local src = fs.join(temporary, "src")
        source.snapshot(component_checkout(repos, name), pins[name], src, M.environment)
        return src
    end

    if pins["tam-moon"] then
        local moon_key = M.cache_key(cache_schema, "tam-moon", pins["tam-moon"], arch, payload)
        moon_tree = record("tam-moon", moon_key, function(temporary)
            local src, dest = from_source("tam-moon", temporary), fs.join(temporary, "dest")
            run_make(src, temporary, nil, "install", prefix, "DESTDIR=" .. dest, "LUA_CMODDIR=/usr/lib/lua/5.5")
            return dest
        end)
        trees[#trees + 1] = moon_tree
    end

    local libtam_key = M.cache_key(cache_schema, "libtam", pins.libtam, arch, pins["tam-moon"] or "untimed")
    local library = record("libtam", libtam_key, function(temporary, target)
        local src, root = from_source("libtam", temporary), fs.join(temporary, "dest")
        run_make(src, temporary, nil, "install", "install-dbus", "install-display", "install-session",
            "install-kms", "install-keymap", "install-tam-session", "install-wire",
            "PREFIX=" .. target, "DESTDIR=" .. root)
        return fs.join(root, target:sub(2))
    end)
    -- Older deliveries shipped a script for tam-macro and predate libtam-actions.
    local keyboard = git(component_checkout(repos, "tam-twig"), "ls-tree", "--name-only",
        pins["tam-twig"], "--", "src/commands/tam-macro/main.c") ~= ""
    if keyboard then M.check_keyboard_archives(library) end
    local link = "LIBTAM_PREFIX=" .. library

    local atom_key = M.cache_key(cache_schema, "tam-atom", pins["tam-atom"], libtam_key, arch, payload)
    local atom = record("tam-atom", atom_key, function(temporary)
        local src = from_source("tam-atom", temporary)
        local dest = fs.join(temporary, "dest")
        run_make(src, temporary, library, "install", prefix, "DESTDIR=" .. dest, link)
        return dest
    end)
    -- The archive, development headers and pkg-config file are build inputs.
    if not compact then trees[#trees + 1] = atom end
    local atom_prefix = "ATOM_PREFIX=" .. fs.join(atom, payload)

    local layout_hash = assert(sha256.file(fs.join(grow_dir, "lua/tam_grow/layout.lua")))
    local bud_repo = fs.join(repos, "tam-bud")
    assert(invoke_git(bud_repo, "cat-file", "-e", pins["tam-bud"] .. ":grow/main.lua").code == 0,
        "cultivar pins a tam-bud without the Lua Grow; rebuild is unsupported, roll back from a retained stage")
    local settings_hash = "lua-session"
    local stem_key = M.cache_key(cache_schema, "tam-stem", pins["tam-stem"], pins.tamlinux,
        libtam_key, atom_key, arch, payload, layout_hash, settings_hash, component_list)
    -- Everything from here on needs only tam-moon, libtam and tam-atom.
    local items = { {
        name = "tam-stem", key = stem_key,
        prepare = function(temporary)
            return make_command(from_source("tam-stem", temporary), temporary, library, "install", prefix,
                "DESTDIR=" .. fs.join(temporary, "dest"), link,
                "CULTIVAR_VERSION=" .. version, "CULTIVAR_NAME=" .. cultivar, "TAM_SOURCE_INSTALL=1", atom_prefix)
        end,
        finish = function(temporary)
            local dest = fs.join(temporary, "dest")
            layout.install(dest)
            write(fs.join(dest, payload, "VERSION"), version .. "\n")
            write(fs.join(dest, payload, "share/tamlinux/version-notes.txt"), notes)
            write(fs.join(dest, payload, "share/tamlinux/components.json"), component_list)
            return dest
        end,
    } }

    local twig = "tam-twig"
    local specs = {
        { name = "tam-bud", guide = true, atom = true },
        { name = "tam-edit", atom = true, opts = { "PKG_CONFIG_PATH=" .. fs.join(library, "lib/pkgconfig") }, desktop = true },
        { name = "tam-last", atom = true, opts = { "TERMINFODIR=/usr/share/terminfo" }, terminal = true },
        { name = "tam-clam", opts = { link } },
        { name = "tam-pane", opts = { link, "XWAYLAND=0" } },
        { name = "tam-grid", opts = { link, "TD_BUILD_ID=" .. pins["tam-grid"]:sub(1, 12) } },
        { name = "tam-view", atom = true, desktop = true },
        { name = "tam-knox", opts = { link } },
        { name = "tam-hide" },
        { name = "tam-keys", atom = true },
        { name = "tam-clif" },
        { name = twig, atom = true, session = true },
        { name = "tam-dump", atom = true, desktop = true },
        { name = "tam-file", atom = true, desktop = true },
        { name = "tam-ring", atom = true },
        { name = "tam-math", atom = true, desktop = true },
    }
    if pins["tam-balm"] then specs[#specs + 1] = { name = "tam-balm", opts = { link } } end
    if pins["tam-lets"] then specs[#specs + 1] = { name = "tam-lets", atom = true } end
    if pins["tam-glot"] then specs[#specs + 1] = { name = "tam-glot", opts = { link } } end
    if pins["tam-taos"] then specs[#specs + 1] = { name = "tam-taos", atom = true } end
    for _, spec in ipairs(specs) do
        local name = spec.name
        local dependencies = { cache_schema, name, pins[name], libtam_key }
        if spec.atom then dependencies[#dependencies + 1] = atom_key end
        if spec.session then
            dependencies[#dependencies + 1] = layout_hash
            dependencies[#dependencies + 1] = settings_hash
        end
        if spec.guide then
            dependencies[#dependencies + 1] = pins["tam-alot"] or "essential-only"
        end
        dependencies[#dependencies + 1] = arch
        dependencies[#dependencies + 1] = payload
        local key = M.cache_key(table.unpack(dependencies))
        local function prepare(temporary)
            local src, dest = from_source(name, temporary), fs.join(temporary, "dest")
            if spec.guide then
                if pins["tam-alot"] then
                    local guide = fs.join(temporary, "tam-alot")
                    source.snapshot(fs.join(repos, "tam-alot"), pins["tam-alot"], guide, M.environment)
                    return make_command(src, temporary, library, "install-full", prefix, "DESTDIR=" .. dest, link, atom_prefix,
                        "TAM_ALOT_SRC=" .. guide, "CULTIVAR_ROOT=/" .. payload,
                        "DATADIR=/" .. payload .. "/share/doc/knowledge", "DOCDIR=/" .. payload .. "/share/doc")
                else
                    return make_command(src, temporary, library, "install", prefix, "DESTDIR=" .. dest, link,
                        atom_prefix,                         "AUTO_ALOT_SRC=", "CULTIVAR_ROOT=/" .. payload,
                        "DATADIR=/" .. payload .. "/share/doc/knowledge", "DOCDIR=/" .. payload .. "/share/doc")
                end
            else
                local opts = { table.unpack(spec.opts or {}) }
                if spec.atom then
                    opts[#opts + 1] = link
                    opts[#opts + 1] = atom_prefix
                end
                return make_command(src, temporary, library, "install", prefix, "DESTDIR=" .. dest,
                    table.unpack(opts))
            end
        end
        local function finish(temporary)
            local dest = fs.join(temporary, "dest")
            if spec.session then
                -- D303: tam-twig installs the graphical session and its commands.
                layout.render_commands(fs.join(dest, payload, "bin"))
                if layout.has_session(dest) then layout.install_session(dest) end
            end
            if spec.desktop then move_desktop(dest, name) end
            if spec.terminal then
                local client = fs.join(dest, payload, "bin/tam-last-client")
                assert(fs.unlink(client))
                write(client, '#!/bin/sh\nexec "$(dirname "$0")/tam-last" --client "$@"\n', directory_mode)
            end
            return dest
        end
        items[#items + 1] = { name = name, key = key, prepare = prepare, finish = finish }
    end
    -- With one or two jobs there is nothing to share, and one source tree at
    -- a time keeps disk and memory use down.
    if job_limit <= 2 then
        for _, item in ipairs(items) do
            trees[#trees + 1] = record(item.name, item.key, function(temporary)
                run_alone(item.prepare(temporary))
                return item.finish(temporary)
            end)
        end
    else
        for _, result in ipairs(M.ensure_batch(cache, items, function(batch, directory)
            M.run_together(batch, directory, job_limit)
        end)) do
            trees[#trees + 1] = result.path
            local list = result.hit and hits or built
            list[#list + 1] = result.name
        end
    end

    local function list(names)
        return #names == 0 and "none" or table.concat(names, ", ")
    end
    print(("Build cache: hit [%s]; built [%s]"):format(list(hits), list(built)))
    return with_tempdir(work, "build-", function(temporary)
        local stage = fs.join(temporary, "payload")
        assert(fs.mkdir(stage))
        local owners = {}
        for _, tree in ipairs(trees) do
            M.clone_tree(tree, stage, owners, fs.basename(fs.dirname(tree)), "")
        end
        if stock == "alpine-openrc" or stock == "void-runit" or stock == "gentoo-openrc" then
            layout.alpine_interpreters(stage)
            layout.drop_systemd(stage)
        else
            layout.adopt_component_units(stage)
            layout.finish_session_units(stage)
        end
        local libtam_lua = fs.join(library, "share/tamlinux/lua")
        if fs.is_dir(libtam_lua) then
            M.clone_tree(libtam_lua, fs.join(stage, "usr/share/tamlinux/lua"))
            M.clone_tree(libtam_lua, fs.join(stage, payload, "share/tamlinux/lua"))
        end
        local man = fs.join(stage, payload, "share/man")
        if fs.is_dir(man) then
            M.clone_tree(man, fs.join(stage, "usr/share/man"))
            M.clone_tree(man, fs.join(stage, payload, "share/doc/man"))
        end
        if keyboard then M.check_keyboard_programs(fs.join(stage, payload, "bin")) end
        local receipt = { version = version, components = pins, files = manifest.inventory(stage) }
        if compact and version == "0.9.3" then
            local size = require("tam_grow.footprint")
            local report = size.measure(stage, receipt, owners)
            local smaller = size.compare(report, size.baseline)
            size.print(report)
            assert(smaller, "0.9.3 must shrink both payload and executable code relative to 0.9.2")
        end
        -- Keep older stage digests stable. Their receipts predate this flag.
        receipt.native_pane = true
        if stock == "alpine-openrc" or stock == "void-runit" or stock == "gentoo-openrc" then receipt.rootstock = stock end
        local bytes = manifest.encode(receipt)
        local digest = sha256.hex(bytes)
        local ready, stages = fs.join(temporary, "ready"), fs.join(work, "stages")
        assert(fs.mkdir(ready))
        assert(fs.makedirs(stages))
        write(fs.join(ready, "manifest.json"), bytes)
        write(fs.join(ready, "owners.json"), manifest.encode(owners))
        assert(fs.rename(stage, fs.join(ready, "payload")))
        files.sync_filesystem(ready)
        local destination = fs.join(stages, digest)
        local moved, message = fs.rename(ready, destination)
        if not moved then
            assert(fs.is_dir(destination) and not fs.is_link(destination), message)
            manifest.verified_stage(destination, digest)
        end
        local link_path = fs.join(temporary, "selected")
        assert(fs.symlink("stages/" .. digest, link_path))
        assert(fs.rename(link_path, fs.join(work, "build")))
        print(("Staged Tamlinux %s (%s) in %s"):format(version, cultivar, destination))
        return destination
    end)
end

return M
