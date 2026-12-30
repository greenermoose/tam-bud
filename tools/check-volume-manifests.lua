#!/usr/bin/env lua5.5
-- Check the cross-volume link manifests against the actual pages (P08).
--
-- The Guide is assembled from two volumes: Volume 0 here (essential
-- pages) and Volume 1 in the sibling tam-alot checkout. A standalone
-- single-volume build strips declared cross-volume links (keeping the
-- words) and rejects undeclared ones, driven by two manifests:
--   knowledge/volume1-pages.tsv  (this repo: Volume 1 pages Volume 0 links to;
--                                 sources aggregated comma-separated per row)
--   tam-alot/knowledge/volume0-pages.tsv (Volume 0 pages Volume 1 links to;
--                                 one row per source)
-- assemble-corpus.lua keys either manifest by target only. This checker
-- is stricter and self-contained: every manifest row must name real
-- pages in the right volumes and, for neutral-keep, a real link; and
-- every actual cross-volume link must have a neutral-keep row, except
-- links a single-volume build satisfies from its own projection
-- (Volume 1 synthesizes index.html and generates the glossary indexes;
-- see assemble-corpus.lua). Those projection targets need no row, but a
-- row naming one is still validated as a pair claim when present.
--
-- Usage: check-volume-manifests.lua [--bud DIR] [--alot DIR]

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
local TAM_PATHS = DIR .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua"
if not package.path:find(LIB_PATH, 1, true) then
    package.path = LIB_PATH .. ";" .. TAM_PATHS .. ";" .. package.path
end

local bit = require("bit")
local posix = require("tam.posix")
local re = require("tam.re")

local M = {}

-- Same anchor pattern assemble-corpus.lua's project_page uses.
local LINK_RE = re.compile([=[(<a\b[^>]*?)\s+href\s*=\s*(["'])(.*?)\2[^>]*>(.*?)</a\s*>]=], bit.bor(re.I, re.S))

local function trim(s) return (s or ""):match("^%s*(.-)%s*$") end

function M.extract_links(text)
    local targets = {}
    LINK_RE:sub(function(m)
        local target = m:group(3):gsub("%?.*$", ""):gsub("#.*$", "")
        if target:sub(-5) == ".html" and not target:find(":", 1, true) then
            targets[target] = true
        end
        return m:group(0)
    end, text or "")
    return targets
end

local function page_set(root)
    local knowledge = posix.join(root, "knowledge")
    local set = {}
    for _, f in ipairs(posix.walk_files(knowledge) or {}) do
        if f.rel:sub(-5) == ".html" then
            set[f.rel] = f.path
        end
    end
    return set
end

-- Targets a standalone Volume 1 build provides itself: the synthesized
-- root index plus the generated glossary indexes (assemble-corpus.lua).
local function volume1_projection(alot_root)
    local exempt = { ["index.html"] = true, ["glossary/index.html"] = true }
    local glossary_dir = posix.join(alot_root, "knowledge", "glossary")
    for _, ent in ipairs(posix.listdir(glossary_dir) or {}) do
        if posix.is_dir(posix.join(glossary_dir, ent)) then
            exempt["glossary/" .. ent .. "/index.html"] = true
        end
    end
    return exempt
end

-- Parse one manifest. Returns rows: { {target=, source=, class=}, ... }
-- or nil, err when the file cannot be read.
function M.parse_manifest(path, header_key, aggregated)
    local text = posix.read_file(path)
    if not text then return nil, "cannot read " .. path end
    local rows = {}
    for line in text:gmatch("[^\n]+") do
        if line:sub(1, 1) ~= "#" then
            local target, sources, class = line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)")
            target = trim(target)
            if target ~= "" and target ~= header_key then
                class = trim(class)
                if aggregated then
                    for raw in (sources .. ","):gmatch("([^,]*),") do
                        local src = trim(raw)
                        if src ~= "" then
                            rows[#rows + 1] = { target = target, source = src, class = class }
                        end
                    end
                else
                    rows[#rows + 1] = { target = target, source = trim(sources), class = class }
                end
            end
        end
    end
    return rows
end

local function check_direction(errors, d)
    -- d: { src_set, dst_set, src_links, manifest_path, header_key,
    --      aggregated, exempt, src_name, dst_name }
    local rows, err = M.parse_manifest(d.manifest_path, d.header_key, d.aggregated)
    if not rows then
        errors[#errors + 1] = err
        return
    end
    local pair_class = {}
    for _, row in ipairs(rows) do
        local key = row.target .. "\t" .. row.source
        if pair_class[key] ~= nil then
            errors[#errors + 1] = "duplicate manifest row " .. row.target ..
                " <- " .. row.source .. " (" .. d.manifest_path .. ")"
        else
            pair_class[key] = row.class
        end
        if row.class ~= "neutral-keep" and row.class ~= "remove-link" then
            errors[#errors + 1] = "manifest row " .. row.target .. " <- " .. row.source ..
                ": unsupported classification '" .. row.class .. "' (" .. d.manifest_path .. ")"
        elseif not d.src_set[row.source] then
            errors[#errors + 1] = "manifest row " .. row.target .. " <- " .. row.source ..
                ": source page not found in " .. d.src_name .. " (" .. d.manifest_path .. ")"
        elseif d.src_set[row.target] then
            errors[#errors + 1] = "manifest row " .. row.target .. " <- " .. row.source ..
                ": target is in the source volume " .. d.src_name .. " (" .. d.manifest_path .. ")"
        elseif not d.dst_set[row.target] and not d.exempt[row.target] then
            errors[#errors + 1] = "manifest row " .. row.target .. " <- " .. row.source ..
                ": target page not found in " .. d.dst_name .. " (" .. d.manifest_path .. ")"
        elseif row.class == "neutral-keep" then
            local links = d.src_links[row.source]
            if not (links and links[row.target]) then
                errors[#errors + 1] = "stale manifest row " .. row.target .. " <- " .. row.source ..
                    ": no such link (" .. d.manifest_path .. ")"
            end
        end
    end
    for source, links in pairs(d.src_links) do
        for target in pairs(links) do
            if d.dst_set[target] and not d.src_set[target] and not d.exempt[target] then
                local class = pair_class[target .. "\t" .. source]
                if class == nil then
                    errors[#errors + 1] = "undeclared cross-volume link " .. target ..
                        " in " .. source .. " (no neutral-keep row in " .. d.manifest_path .. ")"
                elseif class == "remove-link" then
                    errors[#errors + 1] = "link " .. target .. " in " .. source ..
                        " targets a remove-link manifest entry (" .. d.manifest_path .. ")"
                end
            end
        end
    end
end

local function link_map(page_paths)
    local links = {}
    for rel, path in pairs(page_paths) do
        links[rel] = M.extract_links(posix.read_file(path) or "")
    end
    return links
end

-- Returns a sorted list of error strings (empty when both manifests agree
-- with the pages).
function M.check(bud_root, alot_root)
    local errors = {}
    local bud_pages = page_set(bud_root)
    local alot_pages = page_set(alot_root)
    if not next(bud_pages) then
        errors[#errors + 1] = "no Volume 0 pages found under " .. posix.join(bud_root, "knowledge")
    end
    if not next(alot_pages) then
        errors[#errors + 1] = "no Volume 1 pages found under " .. posix.join(alot_root, "knowledge")
    end
    if #errors > 0 then return errors, {} end
    local bud_links = link_map(bud_pages)
    local alot_links = link_map(alot_pages)
    check_direction(errors, {
        src_set = bud_pages, dst_set = alot_pages, src_links = bud_links,
        manifest_path = posix.join(bud_root, "knowledge", "volume1-pages.tsv"),
        header_key = "volume1_path", aggregated = true, exempt = {},
        src_name = "Volume 0", dst_name = "Volume 1",
    })
    check_direction(errors, {
        src_set = alot_pages, dst_set = bud_pages, src_links = alot_links,
        manifest_path = posix.join(alot_root, "knowledge", "volume0-pages.tsv"),
        header_key = "volume0_path", aggregated = false,
        exempt = volume1_projection(alot_root),
        src_name = "Volume 1", dst_name = "Volume 0",
    })
    table.sort(errors)
    return errors, {}
end

function M.main(args)
    local bud_root, alot_root = ".", "../tam-alot"
    local i = 1
    while i <= #args do
        if args[i] == "--bud" and args[i + 1] then
            bud_root = args[i + 1]; i = i + 2
        elseif args[i] == "--alot" and args[i + 1] then
            alot_root = args[i + 1]; i = i + 2
        elseif args[i] == "--help" or args[i] == "-h" then
            io.stdout:write("Usage: check-volume-manifests.lua [--bud DIR] [--alot DIR]\n")
            return 0
        else
            io.stderr:write("check-volume-manifests: unknown argument " .. tostring(args[i]) .. "\n")
            return 1
        end
    end
    local errors = M.check(bud_root, alot_root)
    if #errors > 0 then
        for _, e in ipairs(errors) do
            io.stderr:write("check-volume-manifests: " .. e .. "\n")
        end
        io.stderr:write("check-volume-manifests: " .. #errors .. " error(s)\n")
        return 1
    end
    io.stdout:write("Cross-volume manifests check passed (Volume 0: " .. bud_root ..
        ", Volume 1: " .. alot_root .. ").\n")
    return 0
end

if debug.getinfo(3) == nil and arg and arg[0] and arg[0]:match("[^/]+$") == "check-volume-manifests.lua" then
    os.exit(M.main(arg))
end

return M
