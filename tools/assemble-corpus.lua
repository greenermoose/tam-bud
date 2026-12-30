#!/usr/bin/env lua5.5
-- assemble-corpus.lua: Materialize the essential or complete Guide and regenerate its indexes.

local script_dir = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
package.path = script_dir .. "/?.lua;" .. script_dir .. "/lib/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local ffi = require("ffi")
local bit = require("bit")
local posix = require("tam.posix")
local re = require("tam.re")
local json = require("tam.json")
local sha256 = require("tam.sha256")
local cli = require("tam.cli")
local pipeline = require("corpus_pipeline")

local M = {}

local ROOT = posix.dirname(posix.abspath(script_dir))
local LINK_RE = re.compile([=[(<a\b[^>]*?)\s+href\s*=\s*(["'])(.*?)\2[^>]*>(.*?)</a\s*>]=], bit.bor(re.I, re.S))
local PATHS_RE = re.compile([[((?:<meta\s+name="paths"\s+content="))([^"]*)("\s*/?>)]])
local TOPIC_RE = re.compile([[<meta name="topic" content="([^"]+)"]])

local function trim(s) return (s or ""):match("^%s*(.-)%s*$") end

local function parse_semver_tuple(path)
    local text = posix.read_file(path)
    if not text then return nil end
    local a, b, c = trim(text):match("^(%d+)%.(%d+)%.(%d+)$")
    if not a then return nil end
    return { tonumber(a), tonumber(b), tonumber(c) }
end

local function semver_gt(a, b)
    if not a then return false end
    if not b then return true end
    for i = 1, 3 do
        if a[i] ~= b[i] then return a[i] > b[i] end
    end
    return false
end

local function pick_version_source(bud_root, alot_root)
    local bud_ver = bud_root and posix.join(bud_root, "knowledge", "version") or nil
    local alot_ver = alot_root and posix.join(alot_root, "knowledge", "version") or nil
    local has_bud_v = bud_ver and posix.is_file(bud_ver)
    local has_alot_v = alot_ver and posix.is_file(alot_ver)
    if has_bud_v and has_alot_v then
        if semver_gt(parse_semver_tuple(alot_ver), parse_semver_tuple(bud_ver)) then
            return alot_ver
        end
        return bud_ver
    end
    return has_bud_v and bud_ver or (has_alot_v and alot_ver or nil)
end

-- Detect which repo we're in based on ROOT directory name
local function detect_repo()
    local base = posix.basename(ROOT)
    if base == "tam-bud" then return "bud" end
    if base == "tam-alot" then return "alot" end
    -- Fallback: check for volume-specific manifest files
    if posix.is_file(posix.join(ROOT, "knowledge", "volume1-pages.tsv")) then return "bud" end
    if posix.is_file(posix.join(ROOT, "knowledge", "volume0-pages.tsv")) then return "alot" end
    return "bud" -- default to bud
end

local REPO = detect_repo()

-- Cross-volume link manifests: Volume 1 pages linked from Volume 0
-- (knowledge/volume1-pages.tsv) and Volume 0 pages linked from Volume 1
-- (knowledge/volume0-pages.tsv). A standalone single-volume build strips
-- declared neutral-keep links and rejects undeclared cross-volume links.
local function load_volume_manifest(root_dir, filename, header_key)
    local manifest = {}
    local text = posix.read_file(posix.join(root_dir, "knowledge", filename))
    if not text then return manifest end
    for line in text:gmatch("[^\n]+") do
        if line:sub(1, 1) ~= "#" then
            local path, class = line:match("^([^\t]+)\t[^\t]*\t([^\t]*)")
            path, class = trim(path), trim(class)
            if path ~= "" and path ~= header_key then
                manifest[path] = class
            end
        end
    end
    return manifest
end

function M.project_page(text, paths, path_ids, volume1, volume0, source_rel)
    local step1 = LINK_RE:sub(function(m)
        local address = m:group(3)
        local target = address:gsub("%?.*$", ""):gsub("#.*$", "")
        if target:sub(-5) == ".html" and not target:find(":", 1, true) and not paths[target] then
            -- Check Volume 1 manifest (for Volume 0 -> Volume 1 links)
            local class = volume1 and volume1[target]
            if class == "neutral-keep" then
                -- Single-volume build: the target lives in the other volume.
                -- Keep the words, drop the link so the page has no dead anchor.
                return m:group(4)
            elseif class == "remove-link" then
                error("volume1-pages.tsv: " .. (source_rel or "page") .. " must not link "
                    .. target .. " (classified remove-link)", 0)
            elseif class then
                error("volume1-pages.tsv: " .. (source_rel or "page") .. " has unsupported classification '"
                    .. class .. "' for " .. target, 0)
            end
            -- Check Volume 0 manifest (for Volume 1 -> Volume 0 links)
            class = volume0 and volume0[target]
            if class == "neutral-keep" then
                -- Single-volume build: the target lives in the other volume.
                -- Keep the words, drop the link so the page has no dead anchor.
                return m:group(4)
            elseif class == "remove-link" then
                error("volume0-pages.tsv: " .. (source_rel or "page") .. " must not link "
                    .. target .. " (classified remove-link)", 0)
            elseif class then
                error("volume0-pages.tsv: " .. (source_rel or "page") .. " has unsupported classification '"
                    .. class .. "' for " .. target, 0)
            end
            -- No manifest entry = undeclared cross-volume link = error
            error("undeclared cross-volume link " .. target
                .. " in " .. (source_rel or "page"), 0)
        end
        return m:group(0)
    end, text)
    return PATHS_RE:sub(function(m)
        local retained = {}
        for item in (m:group(2) .. ","):gmatch("([^,]*),") do
            local t = trim(item)
            if t ~= "" then
                local pid = t:match("^([^:]+)")
                if path_ids[pid] then retained[#retained + 1] = t end
            end
        end
        if #retained > 0 then
            return m:group(1) .. table.concat(retained, ", ") .. m:group(3)
        end
        return ""
    end, step1)
end

local function set_times(path, st)
    local ts = ffi.new("struct timespec[2]", {
        { st.atime_sec, st.atime_nsec }, { st.mtime_sec, st.mtime_nsec },
    })
    posix.C.utimensat(posix.AT_FDCWD, path, ts, 0)
end

-- Make dst hold exactly the files in `sources`, a list of { dir, prefix,
-- skip }, writing only what differs. Files are replaced whole, so a running
-- `tam` never reads half a page. Returns the number written and removed.
function M.sync_tree(dst, sources)
    local wanted, written, removed = {}, 0, 0
    assert(posix.makedirs(dst))
    for i = 1, #sources do
        local source = sources[i]
        for _, f in ipairs(posix.walk_files(source.dir, { follow_symlinks = true })) do
            local rel = (source.prefix or "") .. f.rel
            if not (source.skip and source.skip[f.rel]) then wanted[rel] = f end
        end
    end
    local function prune(dir, rel_dir)
        local kept = 0
        for _, name in ipairs(posix.listdir(dir) or {}) do
            local path = posix.join(dir, name)
            local rel = rel_dir .. name
            local st = posix.lstat(path)
            if st and st.is_dir and not wanted[rel] then
                if prune(path, rel .. "/") == 0 then
                    assert(posix.rmtree(path))
                else
                    kept = kept + 1
                end
            elseif st and not (wanted[rel] and st.is_file) then
                assert(posix.rmtree(path))
                removed = removed + 1
            else
                kept = kept + 1
            end
        end
        return kept
    end
    prune(dst, "")
    for rel, f in pairs(wanted) do
        local path = posix.join(dst, rel)
        local text = assert(posix.read_file(f.path))
        local old = posix.stat(path)
        if not old or old.size ~= #text or posix.read_file(path) ~= text then
            assert(posix.atomic_write(path, text, f.stat.perm, { fsync = false }))
            written = written + 1
            old = nil
        end
        if old and old.perm ~= f.stat.perm then posix.chmod(path, f.stat.perm) end
        if not old or old.mtime_sec ~= f.stat.mtime_sec or old.mtime_nsec ~= f.stat.mtime_nsec then
            set_times(path, f.stat)
        end
    end
    return written, removed
end

function M.materialize(tree, sources, has_bud, has_alot)
    local knowledge = posix.join(tree, "knowledge")
    assert(posix.makedirs(knowledge))
    local revisions = {}
    local files = {}
    local rel_list = {}

    -- Identify bud and alot roots up front so combined builds pick bud's version.
    local bud_root = nil
    local alot_root = nil
    for i = 1, #sources do
        local src = sources[i]
        if posix.is_file(posix.join(src, "knowledge", "volume1-pages.tsv")) then
            bud_root = src
        end
        if posix.is_file(posix.join(src, "knowledge", "volume0-pages.tsv")) then
            alot_root = src
        end
    end

    local preferred_version = (has_bud and has_alot) and pick_version_source(bud_root or sources[1], alot_root) or nil

    for i = 1, #sources do
        local content = posix.join(sources[i], "knowledge")
        local seed = posix.join(content, "revisions.json")
        if posix.is_file(seed) then
            local data = json.decode(posix.read_file(seed))
            for k, v in pairs(data) do revisions[k] = v end
        end
        local walked = posix.walk_files(content)
        for j = 1, #walked do
            local f = walked[j]
            local rel = f.rel
            if not pipeline.OUTPUTS[rel] and rel ~= "revisions.json" then
                -- For combined build, keep whichever volume has the higher corpus version
                if rel == "version" and preferred_version and f.path ~= preferred_version then
                    goto continue_walk
                end
                if files[rel] then
                    error("duplicate corpus path: " .. rel, 0)
                end
                files[rel] = f.path
                rel_list[#rel_list + 1] = rel
            end
            ::continue_walk::
        end
    end
    table.sort(rel_list)

    local path_ids = {}
    for i = 1, #rel_list do
        local rel = rel_list[i]
        if rel:sub(1, 6) == "paths/" and rel:sub(-5) == ".html" then
            local tm = TOPIC_RE:search(posix.read_file(files[rel]) or "")
            if tm then path_ids[tm:group(1)] = true end
        end
    end

    local volume1 = nil
    local volume0 = nil
    if has_bud and not has_alot then
        -- Only Volume 0 (bud): strip Volume 0 -> Volume 1 links using volume1-pages.tsv
        volume1 = load_volume_manifest(bud_root or ROOT, "volume1-pages.tsv", "volume1_path")
    elseif has_alot and not has_bud then
        -- Only Volume 1 (alot): strip Volume 1 -> Volume 0 links using volume0-pages.tsv
        volume0 = load_volume_manifest(alot_root or ROOT, "volume0-pages.tsv", "volume0_path")
    end

    -- Each file is read once: the text written here is the text hashed.
    local id_rows, made = {}, {}
    for i = 1, #rel_list do
        local rel = rel_list[i]
        local src = files[rel]
        local dst = posix.join(knowledge, rel)
        local dir = posix.dirname(dst)
        if not made[dir] then
            assert(posix.makedirs(dir))
            made[dir] = true
        end
        local st = posix.stat(src)
        local text, hash = pipeline.read_hashed(src)
        if not st or not text then error("cannot read " .. src, 0) end
        local projected = text
        if #sources == 1 and rel:sub(-5) == ".html" then
            projected = M.project_page(text, files, path_ids, volume1, volume0, rel)
            assert(posix.write_file(dst, projected))
            posix.chmod(dst, st.perm)
        else
            assert(posix.write_file(dst, text))
            posix.chmod(dst, st.perm)
            set_times(dst, st)
        end
        if projected ~= text then hash = pipeline.digest(projected) end
        pipeline.remember(dst, hash)
        id_rows[i] = rel .. "\0" .. hash .. "\n"
    end

    assert(posix.write_file(posix.join(knowledge, "revisions.json"), json.encode(revisions, { sort_keys = true })))
    for _, name in ipairs({ "src", "tools" }) do
        assert(posix.symlink(posix.join(ROOT, name), posix.join(tree, name)))
    end
    local templates_src = nil
    for i = 1, #sources do
        local cand = posix.join(sources[i], "templates")
        if posix.is_dir(cand) then
            templates_src = cand
            break
        end
    end
    if not templates_src and posix.is_dir(posix.join(ROOT, "templates")) then
        templates_src = posix.join(ROOT, "templates")
    end
    if templates_src then
        assert(posix.symlink(templates_src, posix.join(tree, "templates")))
    end
    assert(posix.makedirs(posix.join(tree, "tests")))
    if #sources > 1 then
        assert(posix.symlink(posix.join(ROOT, "tests/guide.lua"), posix.join(tree, "tests/guide.lua")))
    else
        assert(posix.symlink(posix.join(ROOT, "tests/guide-essential.lua"), posix.join(tree, "tests/guide.lua")))
    end

    -- The build id is a hash of every file's path and hash.
    if templates_src then
        local tfiles = posix.walk_files(templates_src)
        table.sort(tfiles, function(a, b) return a.rel < b.rel end)
        for i = 1, #tfiles do
            local _, hash = pipeline.read_hashed(tfiles[i].path)
            id_rows[#id_rows + 1] = "templates/" .. tfiles[i].rel .. "\0" .. (hash or "") .. "\n"
        end
    end
    assert(posix.write_file(posix.join(knowledge, ".build_id"), sha256.hex(table.concat(id_rows)):sub(1, 12) .. "\n"))
    return knowledge
end

local function progress(msg)
    io.stdout:write("  " .. msg .. "\n")
    io.stdout:flush()
end

local function normalize_only_set(list)
    if not list or #list == 0 then return nil end
    local set = {}
    for i = 1, #list do
        local p = list[i]:gsub("^knowledge/", "")
        if p ~= "" then set[p] = true end
    end
    return next(set) and set or nil
end

local function main()
    local opts = cli.parse(arg, {
        flags = { check = true, ["check-all-links"] = true },
        options = { alot = true, bud = true, output = true, reader = true, ["cache-dir"] = true },
        multi = { only = true },
    })
    -- Determine primary source based on REPO
    local sources = {}
    local has_bud = false
    local has_alot = false
    
    if REPO == "bud" then
        sources[1] = ROOT
        has_bud = true
    else
        sources[1] = ROOT
        has_alot = true
    end
    
    local ok, err = pcall(function()
        if opts.alot and opts.alot ~= "" then
            if not posix.is_dir(posix.join(opts.alot, "knowledge")) then
                error("--alot has no knowledge/ directory: " .. opts.alot, 0)
            end
            local alot_abs = posix.realpath(opts.alot) or posix.abspath(opts.alot)
            sources[2] = alot_abs
            has_alot = true
            pipeline.TLDR_BUILDER = posix.join(alot_abs, "tools/build-tldr-index.lua")
        end
        if opts.bud and opts.bud ~= "" then
            if not posix.is_dir(posix.join(opts.bud, "knowledge")) then
                error("--bud has no knowledge/ directory: " .. opts.bud, 0)
            end
            local bud_abs = posix.realpath(opts.bud) or posix.abspath(opts.bud)
            sources[2] = bud_abs
            has_bud = true
        end
        local cache_mode = (has_bud and has_alot) and "combined" or (has_bud and "bud" or "alot")
        local cache_dir = (opts["cache-dir"] and opts["cache-dir"] ~= "")
            and (posix.realpath(opts["cache-dir"]) or posix.abspath(opts["cache-dir"]))
            or posix.join(ROOT, "build", "corpus-cache", cache_mode)
        local only_set = normalize_only_set(opts.only)
        pipeline.load_hashes(cache_dir)
        local work = assert(posix.mkdtemp("tam-corpus-"))
        local wok, werr = pcall(function()
            progress("materializing corpus...")
            local knowledge = M.materialize(work, sources, has_bud, has_alot)
            local rc = pipeline.run(work, opts.check and "check" or "build", opts.reader, false, {
                cache_dir = cache_dir,
                only = only_set,
                check_all_links = opts["check-all-links"] or false,
            })
            if rc ~= 0 then error("__PIPELINE_FAILED__", 0) end
            if opts.output then
                progress("updating " .. opts.output .. "...")
                local sources = { { dir = knowledge, skip = { ["revisions.json"] = true } } }
                local work_templates = posix.join(work, "templates")
                if posix.is_dir(work_templates) then
                    sources[2] = { dir = work_templates, prefix = "templates/" }
                end
                local written, removed = M.sync_tree(opts.output, sources)
                progress(string.format("%d file(s) written, %d removed", written, removed))
            end
        end)
        posix.rmtree(work)
        if not wok then error(werr, 0) end
    end)
    if not ok then
        if tostring(err) ~= "__PIPELINE_FAILED__" then
            io.stderr:write("tam corpus: " .. tostring(err) .. "\n")
        end
        os.exit(1)
    end
    os.exit(0)
end

if debug.getinfo(3) == nil and arg and arg[0] and arg[0]:match("[^/]+$") == "assemble-corpus.lua" then
    main()
end

return M