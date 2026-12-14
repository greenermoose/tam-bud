#!/usr/bin/env luajit
-- Map Tamlinux product components to corpus page mentions (plan 26 W1).
--
-- Inventory (sibling product trees, override with TAMLINUX_ROOT /
-- TAMLINUX_TWIG_ROOT / TAMLINUX_TOOLS_ROOT):
--   - tam-stem/src/commands/<name>/       -> kind command
--   - tam-stem/src/desktop/plugins/fred.*/ -> kind plugin
--   - tam-stem/src/desktop/session/hypr/tamlinux/bindings/*.lua
--                                         -> kind bindings (one row per file)
--   - the same three in tam-twig, the product's sibling, which owns the
--     graphical session since D303; its sources read ../tam-twig/...
--   - tamlinux-tools/src/<name>/ or *.c   -> kind tool
--
-- A component is covered when any knowledge/*.html page contains its id as a
-- whole word. Quality of teaching is out of scope; see corpus-style.md.
--
-- Exemptions: tools/component-coverage-exemptions.tsv (id, kind, reason, date).
--
-- Default: print a human table. --json writes knowledge/component-coverage.json.
-- --check exits 1 when any non-exempt component has no page mention.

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

local posix = require("tam.posix")
local re = require("tam.re")
local json = require("tam.json")

local M = {}

M.KINDS = { "command", "plugin", "bindings", "tool" }
local KINDS_SET = { command = true, plugin = true, bindings = true, tool = true }

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function resolve_dir(p)
    if not p or p == "" then return nil end
    if not posix.is_dir(p) then return nil end
    return posix.realpath(p) or posix.abspath(p)
end

function M.tam_root(args_root)
    return posix.realpath(args_root) or posix.abspath(args_root)
end

function M.resolve_sibling(tam, explicit, env_name, default_name)
    if explicit ~= nil then
        return resolve_dir(explicit)
    end
    local env = os.getenv(env_name)
    if env and env ~= "" then
        return resolve_dir(env)
    end
    local sibling = posix.join(posix.dirname(tam), default_name)
    return resolve_dir(sibling)
end

function M.resolve_tamlinux(tam, explicit)
    local found = M.resolve_sibling(tam, explicit, "TAMLINUX_ROOT", "tam-stem")
    if found ~= nil or explicit ~= nil or (os.getenv("TAMLINUX_ROOT") or "") ~= "" then
        return found
    end
    return M.resolve_sibling(tam, nil, "TAMLINUX_ROOT", "tamlinux")
end

-- tam-twig beside the product tree (D303), or TAMLINUX_TWIG_ROOT.
function M.resolve_twig(product)
    local env = os.getenv("TAMLINUX_TWIG_ROOT")
    if env and env ~= "" then return resolve_dir(env) end
    if product == nil then return nil end
    return resolve_dir(posix.join(posix.dirname(product), "tam-twig"))
end

function M.resolve_tamlinux_tools(tam, explicit)
    return M.resolve_sibling(tam, explicit, "TAMLINUX_TOOLS_ROOT", "tamlinux-tools")
end

function M.tools_inventory(tools_root)
    local rows = {}
    local src = posix.join(tools_root, "src")
    if not posix.is_dir(src) then
        return rows
    end
    local entries = posix.listdir(src) or {}
    for i = 1, #entries do
        local name = entries[i]
        if name:sub(1, 1) ~= "." then
            local full = posix.join(src, name)
            if posix.is_dir(full) then
                rows[#rows + 1] = {
                    id = name,
                    kind = "tool",
                    source = posix.relpath(full, tools_root),
                }
            elseif posix.is_file(full) and name:sub(-2) == ".c" then
                rows[#rows + 1] = {
                    id = name:sub(1, -3),
                    kind = "tool",
                    source = posix.relpath(full, tools_root),
                }
            end
        end
    end
    return rows
end

local function product_inventory(rows, tree, product)
    local commands = posix.join(tree, "src", "commands")
    if posix.is_dir(commands) then
        local entries = posix.listdir(commands) or {}
        for i = 1, #entries do
            local name = entries[i]
            if name:sub(1, 1) ~= "." then
                local full = posix.join(commands, name)
                if posix.is_dir(full) then
                    rows[#rows + 1] = {
                        id = name,
                        kind = "command",
                        source = posix.relpath(full, product),
                    }
                end
            end
        end
    end

    local plugins = posix.join(tree, "src", "desktop", "plugins")
    if posix.is_dir(plugins) then
        local entries = posix.listdir(plugins) or {}
        for i = 1, #entries do
            local name = entries[i]
            if name:sub(1, 5) == "fred." then
                local full = posix.join(plugins, name)
                if posix.is_dir(full) then
                    rows[#rows + 1] = {
                        id = name,
                        kind = "plugin",
                        source = posix.relpath(full, product),
                    }
                end
            end
        end
    end

    local bindings = posix.join(tree, "src", "desktop", "session", "hypr", "tamlinux", "bindings")
    if posix.is_dir(bindings) then
        local entries = posix.listdir(bindings) or {}
        for i = 1, #entries do
            local name = entries[i]
            if name:sub(-4) == ".lua" then
                local full = posix.join(bindings, name)
                rows[#rows + 1] = {
                    id = name,
                    kind = "bindings",
                    source = posix.relpath(full, product),
                }
            end
        end
    end
end

function M.inventory(product, tools_root)
    local rows = {}
    if product ~= nil then
        product_inventory(rows, product, product)
        local twig = M.resolve_twig(product)
        if twig ~= nil and twig ~= product then
            product_inventory(rows, twig, product)
        end
    end

    if tools_root ~= nil then
        local trows = M.tools_inventory(tools_root)
        for i = 1, #trows do
            rows[#rows + 1] = trows[i]
        end
    end
    return rows
end

function M.load_exemptions(path)
    if not posix.is_file(path) then
        return {}
    end
    local data = posix.read_file(path)
    if not data then return {} end
    local out = {}
    local line_no = 0
    local pos = 1
    local len = #data
    while pos <= len do
        local nl = data:find("\n", pos, true)
        local raw
        if nl then
            raw = data:sub(pos, nl - 1)
            pos = nl + 1
        else
            raw = data:sub(pos)
            pos = len + 1
        end
        if raw:sub(-1) == "\r" then raw = raw:sub(1, -2) end
        line_no = line_no + 1
        local line = trim(raw)
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local parts = {}
            local p = 1
            while true do
                local tab = line:find("\t", p, true)
                if not tab then
                    parts[#parts + 1] = line:sub(p)
                    break
                end
                parts[#parts + 1] = line:sub(p, tab - 1)
                p = tab + 1
            end
            if #parts < 4 then
                error(string.format("%s:%d: need id, kind, reason, date (tab-separated)", path, line_no), 0)
            end
            local ident, kind, reason, date = parts[1], parts[2], parts[3], parts[4]
            if not KINDS_SET[kind] then
                error(string.format("%s:%d: kind must be one of ('command', 'plugin', 'bindings', 'tool')", path, line_no), 0)
            end
            out[ident] = { id = ident, kind = kind, reason = reason, date = date }
        end
    end
    return out
end

function M.load_corpus_pages(knowledge)
    local pages = {}
    if not posix.is_dir(knowledge) then return pages end
    local walked = posix.walk_files(knowledge)
    local html_files = {}
    for i = 1, #walked do
        if walked[i].path:sub(-5) == ".html" then
            html_files[#html_files + 1] = walked[i]
        end
    end
    table.sort(html_files, function(a, b) return a.path < b.path end)
    for i = 1, #html_files do
        local text = posix.read_file(html_files[i].path)
        if text ~= nil then
            pages[#pages + 1] = { html_files[i].rel, text }
        end
    end
    return pages
end

function M.match_components(pages, components)
    local hits = {}
    for i = 1, #components do
        hits[components[i].id] = json.array()
    end
    if #components == 0 or #pages == 0 then
        return hits
    end
    local sorted_ids = {}
    for i = 1, #components do
        sorted_ids[i] = components[i].id
    end
    table.sort(sorted_ids, function(a, b)
        if #a ~= #b then return #a > #b end
        return a < b
    end)
    local escaped = {}
    for i = 1, #sorted_ids do
        escaped[i] = re.escape(sorted_ids[i])
    end
    local pattern = re.compile(
        "(?<![A-Za-z0-9_.-])(" .. table.concat(escaped, "|") .. ")(?![A-Za-z0-9_-])"
    )
    for i = 1, #pages do
        local rel, text = pages[i][1], pages[i][2]
        local seen = {}
        for m in pattern:finditer(text) do
            local id = m:group(1)
            if id and not seen[id] and hits[id] then
                seen[id] = true
                local list = hits[id]
                list[#list + 1] = rel
            end
        end
    end
    return hits
end

function M.corpus_blob(knowledge)
    local parts = {}
    if not posix.is_dir(knowledge) then return "" end
    local walked = posix.walk_files(knowledge)
    local html_files = {}
    for i = 1, #walked do
        if walked[i].path:sub(-5) == ".html" then
            html_files[#html_files + 1] = walked[i].path
        end
    end
    table.sort(html_files)
    for i = 1, #html_files do
        local text = posix.read_file(html_files[i])
        if text ~= nil then
            parts[#parts + 1] = text
        end
    end
    return table.concat(parts, "\n")
end

function M.pages_mentioning(knowledge, ident, blob)
    -- Return knowledge-relative paths that contain ident as a whole word.
    local pattern = re.compile("(?<![A-Za-z0-9_.-])" .. re.escape(ident) .. "(?![A-Za-z0-9_-])")
    local hits = {}
    if blob ~= nil and not pattern:search(blob) then
        return hits
    end
    if not posix.is_dir(knowledge) then return hits end
    local walked = posix.walk_files(knowledge)
    local html_files = {}
    for i = 1, #walked do
        if walked[i].path:sub(-5) == ".html" then
            html_files[#html_files + 1] = walked[i]
        end
    end
    table.sort(html_files, function(a, b) return a.path < b.path end)
    for i = 1, #html_files do
        local text = posix.read_file(html_files[i].path)
        if text ~= nil and pattern:search(text) then
            hits[#hits + 1] = html_files[i].rel
        end
    end
    return hits
end

function M.build_report(tam, product, pages, components, comp_hits, tools_root)
    -- Support optional 3rd-arg options table: build_report(tam, product, { tools_root = ... })
    if type(pages) == "table" and pages[1] == nil and (
        pages.tools_root ~= nil or pages.pages ~= nil or pages.components ~= nil or pages.comp_hits ~= nil
    ) then
        local opts = pages
        pages = opts.pages
        components = opts.components
        comp_hits = opts.comp_hits
        tools_root = opts.tools_root
    end

    local exemptions_path = posix.join(tam, "tools", "component-coverage-exemptions.tsv")
    local exemptions = M.load_exemptions(exemptions_path)
    local knowledge = posix.join(tam, "knowledge")
    if components == nil then
        if product ~= nil or tools_root ~= nil then
            components = M.inventory(product, tools_root)
        else
            components = {}
        end
    end
    if pages == nil then
        pages = #components > 0 and M.load_corpus_pages(knowledge) or {}
    end
    if comp_hits == nil then
        comp_hits = M.match_components(pages, components)
    end

    local rows = json.array()
    local comp_ids = {}
    local covered_count, exempt_count, gap_count = 0, 0, 0
    for i = 1, #components do
        local item = components[i]
        comp_ids[item.id] = true
        local matched_pages = comp_hits[item.id] or json.array()
        local exempt = exemptions[item.id]
        local status
        if #matched_pages > 0 then
            status = "covered"
            covered_count = covered_count + 1
        elseif exempt then
            status = "exempt"
            exempt_count = exempt_count + 1
        else
            status = "gap"
            gap_count = gap_count + 1
        end
        local row = {
            id = item.id,
            kind = item.kind,
            source = item.source,
            pages = matched_pages,
            status = status,
        }
        if exempt then
            row.exemption = {
                reason = exempt.reason,
                date = exempt.date,
            }
        end
        rows[#rows + 1] = row
    end

    local unknown_exemptions = json.array()
    for ident in pairs(exemptions) do
        if not comp_ids[ident] then
            unknown_exemptions[#unknown_exemptions + 1] = ident
        end
    end
    table.sort(unknown_exemptions)

    return {
        version = 1,
        product_root = product,
        tools_root = tools_root,
        exemptions_file = posix.relpath(exemptions_path, tam),
        counts = {
            components = #rows,
            covered = covered_count,
            exempt = exempt_count,
            gap = gap_count,
            unknown_exemptions = #unknown_exemptions,
        },
        unknown_exemptions = unknown_exemptions,
        components = rows,
    }
end

function M.print_table(report)
    if report.product_root == nil and report.tools_root == nil then
        io.stdout:write("No tamlinux product tree found (set TAMLINUX_ROOT or keep ../tamlinux).\n")
        io.stdout:write("Skipped component inventory.\n")
        return
    end
    if report.product_root then
        io.stdout:write("Product: " .. report.product_root .. "\n")
    end
    if report.tools_root then
        io.stdout:write("Tools: " .. report.tools_root .. "\n")
    end
    io.stdout:write(string.format(
        "Components: %d  covered: %d  exempt: %d  gap: %d\n",
        report.counts.components,
        report.counts.covered,
        report.counts.exempt,
        report.counts.gap
    ))
    io.stdout:write(string.format("%-8s %-9s %-40s pages\n", "status", "kind", "id"))
    for i = 1, #report.components do
        local row = report.components[i]
        local page_note
        if row.status == "exempt" then
            page_note = (row.exemption and row.exemption.reason) or "exempt"
        elseif row.status == "gap" then
            page_note = "\xe2\x80\x94"
        else
            local shown = {}
            local limit = math.min(3, #row.pages)
            for j = 1, limit do shown[j] = row.pages[j] end
            page_note = table.concat(shown, ", ")
            if #row.pages > 3 then
                page_note = page_note .. string.format(" (+%d)", #row.pages - 3)
            end
        end
        io.stdout:write(string.format("%-8s %-9s %-40s %s\n", row.status, row.kind, row.id, page_note))
    end
    if #report.unknown_exemptions > 0 then
        io.stdout:write("Unknown exemption ids (not in inventory):\n")
        for i = 1, #report.unknown_exemptions do
            io.stdout:write("  " .. report.unknown_exemptions[i] .. "\n")
        end
    end
end

local function print_usage(stream)
    stream:write(
        "usage: report-component-coverage.lua [-h] [--root ROOT] [--tamlinux TAMLINUX]\n" ..
        "                                     [--tamlinux-tools TAMLINUX_TOOLS]\n" ..
        "                                     [--json [PATH]] [--check] [--quiet]\n\n" ..
        "Map Tamlinux product components to corpus page mentions (plan 26 W1).\n\n" ..
        "options:\n" ..
        "  -h, --help            show this help message and exit\n" ..
        "  --root ROOT           tam repository root\n" ..
        "  --tamlinux TAMLINUX   tamlinux product root (default: TAMLINUX_ROOT or ../tamlinux)\n" ..
        "  --tamlinux-tools PATH tamlinux-tools root (default: TAMLINUX_TOOLS_ROOT or ../tamlinux-tools)\n" ..
        "  --json [PATH]         write JSON report (default path: knowledge/component-coverage.json)\n" ..
        "  --check               exit 1 if any non-exempt component has no page mention\n" ..
        "  --quiet               suppress the human table\n"
    )
end

local function parse_args(argv)
    local opts = {
        root = posix.dirname(posix.abspath(DIR)),
        tamlinux = nil,
        tamlinux_tools = nil,
        json_path = nil,
        check = false,
        quiet = false,
        help = false,
    }
    local i = 1
    local n = #argv
    while i <= n do
        local a = argv[i]
        if a == "-h" or a == "--help" then
            opts.help = true
            i = i + 1
        elseif a == "--check" then
            opts.check = true
            i = i + 1
        elseif a == "--quiet" then
            opts.quiet = true
            i = i + 1
        elseif a == "--root" then
            i = i + 1
            if i > n then error("option --root requires a value", 0) end
            opts.root = argv[i]
            i = i + 1
        elseif a:sub(1, 7) == "--root=" then
            opts.root = a:sub(8)
            i = i + 1
        elseif a == "--tamlinux" then
            i = i + 1
            if i > n then error("option --tamlinux requires a value", 0) end
            opts.tamlinux = argv[i]
            i = i + 1
        elseif a:sub(1, 11) == "--tamlinux=" then
            opts.tamlinux = a:sub(12)
            i = i + 1
        elseif a == "--tamlinux-tools" then
            i = i + 1
            if i > n then error("option --tamlinux-tools requires a value", 0) end
            opts.tamlinux_tools = argv[i]
            i = i + 1
        elseif a:sub(1, 17) == "--tamlinux-tools=" then
            opts.tamlinux_tools = a:sub(18)
            i = i + 1
        elseif a == "--json" then
            if i + 1 <= n and argv[i + 1]:sub(1, 1) ~= "-" then
                opts.json_path = argv[i + 1]
                i = i + 2
            else
                opts.json_path = "knowledge/component-coverage.json"
                i = i + 1
            end
        elseif a:sub(1, 7) == "--json=" then
            opts.json_path = a:sub(8)
            i = i + 1
        else
            error("unrecognized argument: " .. a, 0)
        end
    end
    return opts
end

local function report_for_json(report)
    return {
        version = report.version,
        product_root = report.product_root ~= nil and report.product_root or json.null,
        tools_root = report.tools_root ~= nil and report.tools_root or json.null,
        exemptions_file = report.exemptions_file,
        counts = report.counts,
        unknown_exemptions = report.unknown_exemptions,
        components = report.components,
    }
end

function M.main(argv)
    local ok_cli, opts = pcall(parse_args, argv or {})
    if not ok_cli then
        io.stderr:write("report-component-coverage: " .. tostring(opts) .. "\n")
        return 2
    end
    if opts.help then
        print_usage(io.stdout)
        return 0
    end

    local tam = M.tam_root(opts.root)
    local product = M.resolve_tamlinux(tam, opts.tamlinux)
    local tools_root = M.resolve_tamlinux_tools(tam, opts.tamlinux_tools)
    local ok_rep, report = pcall(M.build_report, tam, product, nil, nil, nil, tools_root)
    if not ok_rep then
        io.stderr:write(tostring(report) .. "\n")
        return 1
    end

    if not opts.quiet then
        M.print_table(report)
    end
    if opts.json_path ~= nil then
        local out = opts.json_path
        if out:sub(1, 1) ~= "/" then
            out = posix.join(tam, out)
        end
        posix.makedirs(posix.dirname(out))
        local text = json.encode(report_for_json(report), { indent = 2 }) .. "\n"
        local existing = posix.is_file(out) and posix.read_file(out) or nil
        if existing ~= text then
            posix.write_file(out, text)
            if not opts.quiet then
                io.stdout:write("Wrote " .. posix.relpath(out, tam) .. "\n")
            end
        end
    end

    local gap_count = 0
    for i = 1, #report.components do
        if report.components[i].status == "gap" then
            gap_count = gap_count + 1
        end
    end
    if opts.check and gap_count > 0 then
        io.stderr:write(string.format("--check: %d component(s) uncovered\n", gap_count))
        return 1
    end
    if opts.tamlinux ~= nil and report.product_root == nil then
        io.stderr:write(string.format("--tamlinux: %s is not a directory\n", opts.tamlinux))
        return 1
    end
    if opts.tamlinux_tools ~= nil and report.tools_root == nil then
        io.stderr:write(string.format("--tamlinux-tools: %s is not a directory\n", opts.tamlinux_tools))
        return 1
    end
    if opts.check and report.product_root == nil and report.tools_root == nil then
        if not opts.quiet then
            io.stderr:write("--check: no product tree; skipped check\n")
        end
        return 0
    end
    return 0
end

local is_main = arg and arg[0] and arg[0]:match("report%-component%-coverage%.lua$")
if is_main then
    local argv = {}
    for i = 1, #arg do argv[i] = arg[i] end
    os.exit(M.main(argv))
end

return M
