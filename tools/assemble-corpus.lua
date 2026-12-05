#!/usr/bin/env luajit
-- assemble-corpus.lua: Materialize the essential or complete Guide and regenerate its indexes.

local script_dir = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
package.path = script_dir .. "/?.lua;" .. script_dir .. "/lib/?.lua;" .. package.path

local bit = require("bit")
local posix = require("posix")
local re = require("re")
local json = require("json")
local sha256 = require("sha256")
local cli = require("cli")
local pipeline = require("corpus_pipeline")

local M = {}

local ROOT = posix.dirname(posix.abspath(script_dir))
local LINK_RE = re.compile([=[(<a\b[^>]*?)\s+href\s*=\s*(["'])(.*?)\2]=], bit.bor(re.I, re.S))
local PATHS_RE = re.compile([[((?:<meta\s+name="paths"\s+content="))([^"]*)("\s*/?>)]])
local TOPIC_RE = re.compile([[<meta name="topic" content="([^"]+)"]])

local function trim(s) return (s or ""):match("^%s*(.-)%s*$") end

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

-- Volume 1 pages that Volume 0 links to, declared in knowledge/volume1-pages.tsv.
-- A standalone Volume 0 build cannot serve those pages, so declared links are
-- stripped; an undeclared target is a genuine broken link, not a cross-volume one.
local function load_volume1_manifest(bud_root)
    local manifest = {}
    local text = posix.read_file(posix.join(bud_root, "knowledge", "volume1-pages.tsv"))
    if not text then return manifest end
    for line in text:gmatch("[^\n]+") do
        if line:sub(1, 1) ~= "#" then
            local path, class = line:match("^([^\t]+)\t[^\t]*\t([^\t]*)")
            path, class = trim(path), trim(class)
            if path ~= "" and path ~= "volume1_path" then
                manifest[path] = class
            end
        end
    end
    return manifest
end

-- Volume 0 pages that Volume 1 links to, declared in knowledge/volume0-pages.tsv.
-- A standalone Volume 1 build cannot serve those pages, so declared links are
-- stripped; an undeclared target is a genuine broken link, not a cross-volume one.
local function load_volume0_manifest(alot_root)
    local manifest = {}
    local text = posix.read_file(posix.join(alot_root, "knowledge", "volume0-pages.tsv"))
    if not text then return manifest end
    for line in text:gmatch("[^\n]+") do
        if line:sub(1, 1) ~= "#" then
            local path, class = line:match("^([^\t]+)\t[^\t]*\t([^\t]*)")
            path, class = trim(path), trim(class)
            if path ~= "" and path ~= "volume0_path" then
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
                return m:group(1)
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
                return m:group(1)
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

function M.materialize(tree, sources, has_bud, has_alot)
    local knowledge = posix.join(tree, "knowledge")
    assert(posix.makedirs(knowledge))
    local revisions = {}
    local files = {}
    local rel_list = {}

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
                -- For combined build, skip alot's version file (bud's version takes precedence)
                if rel == "version" and has_bud and has_alot then
                    local src_bud = posix.join(bud_root or sources[1], "knowledge", "version")
                    if posix.is_file(src_bud) and f.path ~= src_bud then
                        -- Skip this version file, bud's version will be used
                        goto continue_walk
                    end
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

    -- Load manifests based on what sources are present
    -- Find the bud and alot source roots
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

    local volume1 = nil
    local volume0 = nil
    
    if has_bud and has_alot then
        -- Both volumes present: keep all cross-volume links (no stripping)
        volume1 = nil
        volume0 = nil
    elseif has_bud and not has_alot then
        -- Only Volume 0 (bud): strip Volume 0 -> Volume 1 links using volume1-pages.tsv
        volume1 = load_volume1_manifest(bud_root or ROOT)
        volume0 = nil
    elseif has_alot and not has_bud then
        -- Only Volume 1 (alot): strip Volume 1 -> Volume 0 links using volume0-pages.tsv
        volume1 = nil
        volume0 = load_volume0_manifest(alot_root or ROOT)
    end

    for i = 1, #rel_list do
        local rel = rel_list[i]
        local src = files[rel]
        local dst = posix.join(knowledge, rel)
        assert(posix.makedirs(posix.dirname(dst)))
        if #sources == 1 and rel:sub(-5) == ".html" then
            assert(posix.write_file(dst, M.project_page(posix.read_file(src) or "", files, path_ids, volume1, volume0, rel)))
            -- copy mtime/perm
            local st = posix.stat(src)
            if st then posix.chmod(dst, st.perm) end
        else
            assert(posix.copy_file(src, dst, true))
        end
    end

    assert(posix.write_file(posix.join(knowledge, "revisions.json"), json.encode(revisions, { sort_keys = true })))
    for _, name in ipairs({ "src", "tools" }) do
        assert(posix.symlink(posix.join(ROOT, name), posix.join(tree, name)))
    end
    assert(posix.makedirs(posix.join(tree, "tests")))
    if #sources > 1 then
        if posix.is_file(posix.join(ROOT, "tests/guide.lua")) then
            assert(posix.symlink(posix.join(ROOT, "tests/guide.lua"), posix.join(tree, "tests/guide.lua")))
        else
            assert(posix.symlink(posix.join(ROOT, "tests/guide.sh"), posix.join(tree, "tests/guide.sh")))
        end
    else
        if posix.is_file(posix.join(ROOT, "tests/guide-essential.lua")) then
            assert(posix.symlink(posix.join(ROOT, "tests/guide-essential.lua"), posix.join(tree, "tests/guide.lua")))
        else
            assert(posix.symlink(posix.join(ROOT, "tests/guide-essential.sh"), posix.join(tree, "tests/guide.sh")))
        end
    end

    local id_chunks = {}
    for i = 1, #rel_list do
        local rel = rel_list[i]
        id_chunks[#id_chunks + 1] = rel .. "\0" .. (posix.read_file(posix.join(knowledge, rel)) or "")
    end
    assert(posix.write_file(posix.join(knowledge, ".build_id"), sha256.hex(table.concat(id_chunks)):sub(1, 12) .. "\n"))
    return knowledge
end

local function main()
    local opts = cli.parse(arg, {
        flags = { check = true },
        options = { alot = true, bud = true, output = true, reader = true },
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
        local work = assert(posix.mkdtemp("tam-corpus-"))
        local wok, werr = pcall(function()
            local knowledge = M.materialize(work, sources, has_bud, has_alot)
            local rc = pipeline.run(work, opts.check and "check" or "build", opts.reader)
            if rc ~= 0 then error("__PIPELINE_FAILED__", 0) end
            local entries = json.decode(posix.read_file(posix.join(knowledge, "index.json")))
            local available = {}
            for _, f in ipairs(posix.walk_files(knowledge)) do available[f.rel] = true end
            local builder = pipeline.load_module("build-index")
            for i = 1, #entries do
                local entry = entries[i]
                local rel = entry.path
                local doc = builder.LearningHTML(posix.read_file(posix.join(knowledge, rel)) or "")
                local broken = pipeline.broken_internal_links(doc.hrefs, available, entry.search.anchors)
                if #broken > 0 then
                    error(rel .. ": unresolved links: " .. table.concat(broken, ", "), 0)
                end
            end
            if opts.output then
                if posix.exists(opts.output) then posix.rmtree(opts.output) end
                assert(posix.copytree(knowledge, opts.output, function(name)
                    return name == "revisions.json"
                end))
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