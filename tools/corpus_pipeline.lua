#!/usr/bin/env lua
-- corpus_pipeline.lua: Incremental corpus build/check/preview with a disposable content-addressed cache.

local script_dir = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
package.path = script_dir .. "/?.lua;" .. script_dir .. "/lib/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local bit = require("bit")
local posix = require("tam.posix")
local re = require("tam.re")
local json = require("tam.json")
local sha256 = require("tam.sha256")
local html = require("html")
local proc = require("tam.proc")
local cli = require("tam.cli")

local M = {}

M.SCHEMA = 6 -- single-pass cache envelope (TAM_CACHE_V6: derived rows carry has_sandbox/has_quiz)
M.TLDR_BUILDER = posix.join(script_dir, "build-tldr-index.lua")
M.OUTPUTS = {
    ["index.tsv"] = true, ["index.json"] = true, ["index.parents.tsv"] = true,
    ["index.kinds.tsv"] = true, ["index.skills.tsv"] = true, ["index.paths.tsv"] = true,
    ["index.search.tsv"] = true, ["index.anchors.tsv"] = true,
    ["coverage.json"] = true, ["metrics.json"] = true, ["component-coverage.json"] = true,
    ["tldr/index.tsv"] = true, [".build_id"] = true,
}

local REVISION_RE = re.compile([[^Rev [1-9][0-9]* Last updated \d{4}-\d{2}-\d{2} \d{2}:\d{2}$]], re.M)

local function trim(s) return (s or ""):match("^%s*(.-)%s*$") end
local function starts_with(s, p) return s:sub(1, #p) == p end
local function ends_with(s, suf) return #s >= #suf and s:sub(-#suf) == suf end

function M.digest(data)
    return sha256.hex(data or "")
end

function M.fingerprint(val)
    return M.digest(json.encode(val, { sort_keys = true, compact = true }))
end

local loaded_mods = {}
function M.load_module(name)
    local path = (name == "build-tldr-index") and M.TLDR_BUILDER or posix.join(script_dir, name .. ".lua")
    if loaded_mods[path] then return loaded_mods[path] end
    local mod = dofile(path)
    loaded_mods[path] = mod
    return mod
end

function M.atomic_write(path, content)
    assert(posix.atomic_write(path, content, nil, { skip_identical = true }))
end

local function progress(msg)
    io.stdout:write("  " .. msg .. "\n")
    io.stdout:flush()
end

local function read_cache(path)
    local text = posix.read_file(path)
    if not text then return {} end
    local checksum, payload = text:match("^TAM_CACHE_V5 (%x+)\n(.*)$")
    if not checksum or not payload then return {} end
    if M.digest(payload) ~= checksum then return {} end
    local ok, state = pcall(json.decode, payload)
    if ok and type(state) == "table" and state.schema == M.SCHEMA and type(state.pages) == "table" then
        return state
    end
    return {}
end

local function save_cache(path, state)
    local payload = json.encode(state, { sort_keys = false, compact = true })
    M.atomic_write(path, "TAM_CACHE_V5 " .. M.digest(payload) .. "\n" .. payload)
end

local function git(root, ...)
    if not posix.exists(posix.join(root, ".git")) then return "" end
    local argv = { "git", "-C", root, ... }
    local r = proc.run(argv, { capture = true })
    return r.code == 0 and trim(r.stdout) or ""
end

function M.history_key(root, head)
    local dir = posix.join(root, ".git")
    if posix.is_file(dir) then
        local marker = trim(posix.read_file(dir) or "")
        if starts_with(marker, "gitdir: ") then
            dir = posix.realpath(posix.join(root, marker:sub(9))) or posix.abspath(posix.join(root, marker:sub(9)))
        end
    end
    local common = posix.join(dir, "commondir")
    if posix.is_file(common) then
        local c = trim(posix.read_file(common) or "")
        dir = posix.realpath(posix.join(dir, c)) or posix.abspath(posix.join(dir, c))
    end
    local paths = {
        posix.join(dir, "shallow"),
        posix.join(dir, "info/grafts"),
        posix.join(dir, "packed-refs"),
    }
    local repl = posix.join(dir, "refs/replace")
    if posix.is_dir(repl) then
        for _, f in ipairs(posix.walk_files(repl)) do
            paths[#paths + 1] = f.path
        end
    end
    local metadata = json.array()
    for i = 1, #paths do
        if posix.is_file(paths[i]) then
            metadata[#metadata + 1] = { posix.relpath(paths[i], dir), M.digest(posix.read_file(paths[i])) }
        end
    end
    return M.fingerprint({
        head, metadata,
        os.getenv("GIT_NO_REPLACE_OBJECTS") or json.null,
        os.getenv("GIT_REPLACE_REF_BASE") or json.null,
    })
end

function M.signatures(knowledge)
    local out = {}
    local files = posix.walk_files(knowledge, { follow_symlinks = true })
    for i = 1, #files do
        local f = files[i]
        if not M.OUTPUTS[f.rel] then
            local st = posix.stat(f.path)
            if st then
                out[f.rel] = { st.size, st.mtime_sec, st.mtime_nsec }
            end
        end
    end
    return out
end

local function sigs_equal(a, b)
    for k, v in pairs(a) do
        local bv = b[k]
        if not bv or v[1] ~= bv[1] or v[2] ~= bv[2] or v[3] ~= bv[3] then return false end
    end
    for k in pairs(b) do
        if not a[k] then return false end
    end
    return true
end

function M.snapshot(root, coverage)
    local knowledge = posix.join(root, "knowledge")
    if not posix.is_dir(knowledge) then
        error("CorpusError: knowledge/: no corpus directory", 0)
    end
    local before = M.signatures(knowledge)
    local texts, hashes = {}, {}
    local rels = {}
    for rel in pairs(before) do rels[#rels + 1] = rel end
    table.sort(rels)
    for i = 1, #rels do
        local rel = rels[i]
        if ends_with(rel, ".html") or ends_with(rel, ".md") or ends_with(rel, ".json") or rel == "version" then
            local data = posix.read_file(posix.join(knowledge, rel)) or ""
            hashes[rel] = M.digest(data)
            texts[rel] = data
        end
    end
    local deps = {}
    local tools_dir = posix.join(root, "tools")
    if posix.is_dir(tools_dir) then
        for _, name in ipairs(posix.listdir(tools_dir) or {}) do
            if ends_with(name, ".lua") then
                local p = posix.join(tools_dir, name)
                deps["tools/" .. name] = posix.is_file(p) and M.digest(posix.read_file(p)) or json.null
            end
        end
    end
    for _, rel in ipairs({
        "src/render.c", "src/html_entities.inc", "src/tam.c", "src/install.c",
        "tests/guide.lua", "tests/guide.sh", "tools/component-coverage-exemptions.tsv",
    }) do
        local p = posix.join(root, rel)
        deps[rel] = posix.is_file(p) and M.digest(posix.read_file(p)) or json.null
    end
    local product = coverage.resolve_tamlinux(root, nil)
    local components = product and coverage.inventory(product) or json.array()
    local head = git(root, "rev-parse", "HEAD")
    return {
        signatures = before,
        texts = texts,
        hashes = hashes,
        dependencies = deps,
        head = head,
        history_key = M.history_key(root, head),
        product = product,
        components = components,
        tldr_present = posix.is_dir(posix.join(knowledge, "tldr/pages")),
    }
end

local function stable(root, snap, coverage)
    if posix.is_dir(posix.join(root, "knowledge/tldr/pages")) ~= snap.tldr_present then return false end
    if not sigs_equal(M.signatures(posix.join(root, "knowledge")), snap.signatures) then return false end
    local head = git(root, "rev-parse", "HEAD")
    if head ~= snap.head or M.history_key(root, head) ~= snap.history_key then return false end
    for rel, expected in pairs(snap.dependencies) do
        local p = posix.join(root, rel)
        local cur = posix.is_file(p) and M.digest(posix.read_file(p)) or json.null
        if cur ~= expected then return false end
    end
    local product = coverage.resolve_tamlinux(root, nil)
    if product ~= snap.product then return false end
    local cur_comp = product and coverage.inventory(product) or json.array()
    return M.fingerprint(cur_comp) == M.fingerprint(snap.components)
end

local function which_exec(name)
    local found = posix.which(name)
    if not found then return nil end
    return posix.realpath(found) or posix.abspath(found)
end

function M.reader_path(root, requested)
    local explicit = requested or os.getenv("TAM_READER")
    if explicit == "" then explicit = nil end
    local cand = explicit
    if not cand then
        local local_tam = posix.join(root, "build/tam")
        if which_exec(local_tam) then cand = local_tam else cand = "tam" end
    end
    local found = which_exec(cand)
    if not found then
        error("CorpusError: no executable reader; run make command separately, or set TAM_READER=/path/to/tam", 0)
    end
    return found
end

function M.page_summary(builder, root, rel, text, history)
    local errors = json.array()
    local entry = builder.parse_page(root, posix.join(root, "knowledge", rel), rel, errors, history, text)
    local doc = builder.LearningHTML(text)
    local fields = builder.document_fields(doc)
    local sections = json.array()
    for i = 1, #fields.sections do
        local s = fields.sections[i]
        sections[i] = {
            tag = s.tag, attrs = s.attrs,
            text = json.array({ table.concat(s.text, " ") }),
            links = s.links, quiz = s.quiz,
            ["sandbox-example"] = s["sandbox-example"],
            ["first-time"] = s["first-time"], tamlinux = s.tamlinux,
        }
    end
    return {
        entry = entry,
        errors = errors,
        crumbs = builder.breadcrumb_parts(text) or json.null,
        learning = { refs = fields.refs, reference_ids = fields.reference_ids, sections = sections },
        derived = { anchors = fields.anchors, heading_texts = fields.heading_texts, search_text = fields.search_text,
            has_sandbox = fields.has_sandbox, has_quiz = fields.has_quiz },
        links = doc.hrefs,
    }
end

local function anchor_matches(fragment, anchors)
    local target = html.unquote(fragment):lower()
    if target == "" then return false end
    for i = 1, #anchors do
        local row = anchors[i]
        local name = type(row) == "table" and row.name or row
        if type(name) == "string" then
            local lowered = name:lower()
            if type(row) == "table" and row.source == "heading" then
                if lowered:find(target, 1, true) then return true end
            elseif target == lowered then
                return true
            end
        end
    end
    return false
end

function M.broken_internal_links(hrefs, available, anchors)
    anchors = anchors or {}
    local broken = {}
    for i = 1, #hrefs do
        local href = hrefs[i]
        local external = false
        for _, pref in ipairs({ "://", "mailto:", "man:", "tam:", "info:", "tldr:" }) do
            if href:find(pref, 1, true) then external = true; break end
        end
        if not external then
            local hpos = href:find("#", 1, true)
            local target = hpos and href:sub(1, hpos - 1) or href
            local fragment = hpos and href:sub(hpos + 1) or ""
            local page = target:gsub("%?.*$", "")
            if not page:find("://", 1, true) then
                if page ~= "" then
                    if starts_with(page, "/") or page:find("..", 1, true) or not available[page] then
                        broken[#broken + 1] = href
                    elseif hpos and fragment ~= "" then
                        broken[#broken + 1] = href
                    end
                elseif hpos and fragment ~= "" and not anchor_matches(fragment, anchors) then
                    broken[#broken + 1] = href
                end
            end
        end
    end
    return broken
end

function M.identity(root)
    local cid = git(root, "log", "-n", "1", "--format=%h", "--", "knowledge", "tools")
    if cid ~= "" then
        if git(root, "status", "--porcelain", "--", "knowledge", "tools") ~= "" then
            cid = cid .. "-dirty"
        end
        M.atomic_write(posix.join(root, "knowledge/.build_id"), cid .. "\n")
    end
end

local function copy_entry_fields(src)
    local out = {}
    for _, k in ipairs({
        "topic", "path", "title", "summary", "keywords", "levels", "track",
        "parent", "prereqs", "kind", "skills", "paths",
        "path_category", "path_order", "path_outcome",
        "path_prerequisites", "path_time", "search_boost",
        "search_exclude", "rev", "updated",
    }) do
        out[k] = src[k]
    end
    return out
end

function M.process(root, mode, state, snap, reader, opts)
    opts = opts or {}
    local only_set = opts.only
    local check_all_links = opts.check_all_links or false
    local builder = M.load_module("build-index")
    local coverage_tool = M.load_module("report-component-coverage")
    local linter, entity_source
    if mode == "check" then
        linter = M.load_module("lint-corpus")
        entity_source = linter.entity_source(root)
    end
    local tool_key = M.fingerprint({
        M.SCHEMA, "lua55", snap.dependencies, entity_source and M.digest(entity_source),
    })
    if state.tools ~= tool_key then state = {} end
    local non_hashed_sigs = {}
    for rel, sig in pairs(snap.signatures) do
        if snap.hashes[rel] == nil then non_hashed_sigs[rel] = sig end
    end
    local build_key = M.fingerprint({
        snap.hashes, non_hashed_sigs, snap.history_key,
        tostring(snap.product or ""), snap.components, snap.tldr_present, tool_key,
    })

    if (mode == "index" or mode == "build") and state.build_key == build_key and state.outputs then
        local outputs = state.outputs
        if mode == "index" or outputs["component-coverage.json"] then
            if not stable(root, snap, coverage_tool) then
                error("UnstableInputs: corpus inputs changed while processing", 0)
            end
            for rel, text in pairs(outputs) do
                if mode ~= "index" or rel ~= "component-coverage.json" then
                    M.atomic_write(posix.join(root, "knowledge", rel), text)
                end
            end
            M.identity(root)
            if not stable(root, snap, coverage_tool) then
                error("UnstableInputs: corpus inputs changed while publishing", 0)
            end
            local np = 0
            for _ in pairs(state.pages) do np = np + 1 end
            io.stdout:write(string.format("Corpus: %d pages, 0 parsed; indexes current.\n", np))
            return state
        end
    end

    local history
    if state.history_key == snap.history_key and state.history then
        history = state.history
    else
        history = builder.load_all_git_page_revisions(root)
    end

    local pages, entries, errors = {}, json.array(), {}
    local changed = 0
    local total_html = 0
    local rels = {}
    for rel in pairs(snap.texts) do rels[#rels + 1] = rel end
    table.sort(rels)

    for i = 1, #rels do
        local rel = rels[i]
        if ends_with(rel, ".html") then
            total_html = total_html + 1
            local old = state.pages and state.pages[rel]
            if not (old and old.hash == snap.hashes[rel]) then
                changed = changed + 1
            end
        end
    end
    progress(string.format("parsing pages (%d changed / %d total)...", changed, total_html))

    changed = 0
    for i = 1, #rels do
        local rel = rels[i]
        if ends_with(rel, ".html") then
            local text = snap.texts[rel]
            local old = state.pages and state.pages[rel]
            local row
            if old and old.hash == snap.hashes[rel] then
                row = old
            else
                row = M.page_summary(builder, root, rel, text, history)
                row.hash = snap.hashes[rel]
                changed = changed + 1
            end
            local entry = copy_entry_fields(row.entry)
            entry.rev, entry.updated = builder.git_page_revision(root, posix.join(root, "knowledge", rel), rel, history)
            entries[#entries + 1] = entry
            for j = 1, #row.errors do errors[#errors + 1] = row.errors[j] end
            pages[rel] = row
        end
    end

    progress("building corpus indexes...")

    local version = trim(snap.texts.version or "")
    if not version:match("^%d+%.%d+%.%d+") then
        errors[#errors + 1] = string.format("knowledge/version: invalid or missing version '%s'", version)
    else
        builder.check_hierarchy(posix.join(root, "knowledge"), entries, version, errors, pages)
    end
    builder.validate_global_entries(entries, errors)

    local parsed, documents = {}, {}
    for rel, row in pairs(pages) do
        parsed[rel] = row.learning
        documents[rel] = row.derived
    end
    local warnings = {}
    local learning = builder.learning_metadata(posix.join(root, "knowledge"), entries, errors, warnings, parsed)
    builder.prepare_search(entries, documents, errors)
    builder.validate_path_pages(posix.join(root, "knowledge"), entries, errors, warnings, version, snap.texts)
    builder.validate_path_presentation(entries, errors, warnings, version)

    if #errors > 0 then
        local msgs = {}
        for i = 1, #errors do msgs[i] = "Error: " .. errors[i] end
        error("CorpusError: " .. table.concat(msgs, "\n"), 0)
    end

    local metric_pages = json.array()
    for i = 1, #entries do
        local rel = entries[i].path
        local row = pages[rel]
        metric_pages[#metric_pages + 1] = builder.metric_page(rel, entries[i].kind, {
            search_text = row.derived.search_text,
            sections = row.learning.sections, refs = row.learning.refs,
            has_sandbox = row.derived.has_sandbox, has_quiz = row.derived.has_quiz,
        }, row.links)
    end
    local outputs = builder.index_outputs(entries, learning, builder.page_metrics(metric_pages))

    -- Component coverage
    local inventory_key = M.fingerprint({ tostring(snap.product or ""), snap.components })
    if mode ~= "index" then
        local components = snap.components
        local ids = {}
        for i = 1, #components do ids[i] = components[i].id end
        table.sort(ids, function(a, b) return #a > #b end)
        local union = nil
        if #ids > 0 then
            local esc = {}
            for i = 1, #ids do esc[i] = re.escape(ids[i]) end
            union = re.compile("(?<![A-Za-z0-9_.-])(" .. table.concat(esc, "|") .. ")(?![A-Za-z0-9_-])")
        end
        for rel, row in pairs(pages) do
            if row.inventory ~= inventory_key then
                local seen_m, mentions = {}, json.array()
                if union then
                    for m in union:finditer(snap.texts[rel]) do
                        local g = m:group(1)
                        if not seen_m[g] then seen_m[g] = true; mentions[#mentions + 1] = g end
                    end
                    table.sort(mentions)
                end
                row.mentions = mentions
                row.inventory = inventory_key
            end
        end
        local hits = {}
        for i = 1, #components do
            local cid = components[i].id
            local h = json.array()
            for rel, row in pairs(pages) do
                for j = 1, #(row.mentions or {}) do
                    if row.mentions[j] == cid then h[#h + 1] = rel; break end
                end
            end
            table.sort(h)
            hits[cid] = h
        end
        local exemptions = coverage_tool.load_exemptions(posix.join(root, "tools/component-coverage-exemptions.tsv"))
        local report = coverage_tool.build_report(root, snap.product, exemptions, components, hits)
        outputs["component-coverage.json"] = json.encode(report, { indent = 2, sort_keys = true }) .. "\n"
        if mode == "check" and os.getenv("SKIP_COVERAGE_CHECK") ~= "1" then
            if report.counts and report.counts.gap and report.counts.gap > 0 then
                error("CorpusError: component coverage gaps; run tools/report-component-coverage.lua for details", 0)
            end
        end
    end

    -- tldr index
    local tldr = {}
    for rel, h in pairs(snap.hashes) do
        if starts_with(rel, "tldr/pages/") and ends_with(rel, ".md") then tldr[rel] = h end
    end
    local tldr_key = M.fingerprint({ tldr, snap.tldr_present })
    local tldr_output = ""
    if snap.tldr_present then
        local cached_tldr = state.tldr_output or (state.outputs and state.outputs["tldr/index.tsv"])
        if state.tldr_key == tldr_key and cached_tldr then
            tldr_output = cached_tldr
        else
            local mod = M.load_module("build-tldr-index")
            local rows = {}
            for rel in pairs(tldr) do
                local plat, fname = rel:match("^tldr/pages/([^/]+)/([^/]+)%.md$")
                if plat and fname then
                    local sum = mod.extract_summary(snap.texts[rel]):gsub("\t", " ")
                    rows[#rows + 1] = { fname, plat, sum }
                end
            end
            table.sort(rows, function(a, b)
                if a[1] ~= b[1] then return a[1] < b[1] end
                local oa = mod.PLATFORM_ORDER[a[2]] or 99
                local ob = mod.PLATFORM_ORDER[b[2]] or 99
                if oa ~= ob then return oa < ob end
                return a[2] < b[2]
            end)
            local lines = { "name\tplatform\tsummary\n" }
            for i = 1, #rows do
                lines[#lines + 1] = rows[i][1] .. "\t" .. rows[i][2] .. "\t" .. rows[i][3] .. "\n"
            end
            tldr_output = table.concat(lines)
        end
        outputs["tldr/index.tsv"] = tldr_output
    end

    local available = {}
    for rel in pairs(snap.signatures) do available[rel] = true end
    for rel in pairs(outputs) do available[rel] = true end
    for rel in pairs(M.OUTPUTS) do
        if posix.is_file(posix.join(root, "knowledge", rel)) then available[rel] = true end
    end

    if mode == "build" then
        for rel, row in pairs(pages) do
            local anchors = row.derived and row.derived.anchors or {}
            local broken = M.broken_internal_links(row.links, available, anchors)
            if #broken > 0 then
                error("CorpusError: " .. rel .. ": unresolved links: " .. table.concat(broken, ", "), 0)
            end
        end
    elseif mode == "check" then
        local rules = linter.load_rules(root, entity_source)
        local findings = {}
        local lint_count = 0
        for rel, row in pairs(pages) do
            if not only_set or only_set[rel] then
                if not row.lint or only_set then
                    lint_count = lint_count + 1
                end
            end
        end
        progress(string.format("linting %d page(s) & checking links...", lint_count))
        for rel, row in pairs(pages) do
            local should_lint = (not only_set) or only_set[rel]
            if should_lint then
                if not row.lint or only_set then
                    row.lint = linter.check_page("knowledge/" .. rel, snap.texts[rel], rules, available)
                end
                for i = 1, #row.lint do findings[#findings + 1] = row.lint[i] end
            end
            if should_lint or check_all_links then
                local anchors = row.derived and row.derived.anchors or {}
                local broken = M.broken_internal_links(row.links, available, anchors)
                for i = 1, #broken do
                    findings[#findings + 1] = { "knowledge/" .. rel, 0, "LINK", "broken internal link: " .. broken[i] }
                end
            end
        end
        if #findings > 0 then
            local uniq, list = {}, {}
            for i = 1, #findings do
                local f = findings[i]
                local line = string.format("%s:%d: %s: %s", f[1], f[2], f[3], f[4])
                if not uniq[line] then uniq[line] = true; list[#list + 1] = { f[1], f[2], f[3], f[4], line } end
            end
            table.sort(list, function(a, b)
                if a[1] ~= b[1] then return a[1] < b[1] end
                if a[2] ~= b[2] then return a[2] < b[2] end
                if a[3] ~= b[3] then return a[3] < b[3] end
                return a[4] < b[4]
            end)
            local out = {}
            for i = 1, #list do out[i] = list[i][5] end
            error("CorpusError: " .. table.concat(out, "\n"), 0)
        end
    end

    if not stable(root, snap, coverage_tool) then
        error("UnstableInputs: corpus inputs changed while processing", 0)
    end
    for rel, text in pairs(outputs) do
        M.atomic_write(posix.join(root, "knowledge", rel), text)
    end
    M.identity(root)

    local next_state = {
        schema = M.SCHEMA, tools = tool_key, head = snap.head,
        history = history, history_key = snap.history_key, pages = pages,
        tldr_key = tldr_key,
        behavior = state.behavior, build_key = build_key, outputs = outputs,
    }

    local rendered = 0
    if mode == "check" then
        local rbin = M.reader_path(root, reader)
        local env_sub = {}
        for k, v in pairs(posix.environ()) do
            if starts_with(k, "TAM_") or starts_with(k, "XDG_") or starts_with(k, "LC_")
                    or k == "LANG" or k == "TERM" or k == "HOME" then
                env_sub[k] = v
            end
        end
        local reader_key = M.fingerprint({ rbin, M.digest(posix.read_file(rbin)), env_sub, version })
        local pending = {}
        for i = 1, #entries do
            local entry = entries[i]
            local rel = entry.path
            local key = M.fingerprint({ reader_key, pages[rel].hash, entry })
            if only_set then
                if only_set[rel] then
                    pending[#pending + 1] = { rel = rel, key = key }
                end
            elseif pages[rel].render ~= key then
                pending[#pending + 1] = { rel = rel, key = key }
            end
        end
        if #pending > 0 then
            progress(string.format("rendering %d page(s) with tam...", #pending))
            local env = posix.environ()
            env.TAM_KNOWLEDGE_DIR = posix.join(root, "knowledge")
            local specs = {}
            for i = 1, #pending do
                specs[i] = {
                    argv = { rbin, "show", "--pipe", pending[i].rel:sub(1, -6) },
                    env = env,
                    tag = pending[i].rel,
                }
            end
            local workers = math.min(8, posix.cpu_count())
            local done_count = 0
            local total_pending = #pending
            local ok, perr = proc.run_pool(specs, workers, function(spec, res)
                if res.code ~= 0 or res.stdout == "" then
                    return false, spec.tag .. ": reader produced no text: " .. trim(res.stdout)
                end
                if not REVISION_RE:search(res.stdout) then
                    return false, spec.tag .. ": reader missing Rev <N> Last updated <YYYY-MM-DD HH:MM> stamp; check TAM_READER compatibility"
                end
                if res.stdout:find("\x1b", 1, true) then
                    return false, spec.tag .. ": piped output contains escape sequences"
                end
                done_count = done_count + 1
                if total_pending > 50 and (done_count % 250 == 0 or done_count == total_pending) then
                    progress(string.format("  rendered %d/%d...", done_count, total_pending))
                end
                return true
            end)
            if not ok then error("CorpusError: " .. tostring(perr), 0) end
            for i = 1, #pending do
                pages[pending[i].rel].render = pending[i].key
            end
            rendered = #pending
        end

        if not only_set then
            local sig_keys = {}
            for k in pairs(snap.signatures) do sig_keys[#sig_keys + 1] = k end
            table.sort(sig_keys)
            local bid = posix.read_file(posix.join(root, "knowledge/.build_id")) or ""
            local behavior_key = M.fingerprint({ reader_key, snap.hashes, sig_keys, outputs, bid })
            if state.behavior ~= behavior_key then
                progress("running guide tests...")
                local guide_lua = posix.join(root, "tests/guide.lua")
                local guide_sh = posix.join(root, "tests/guide.sh")
                local cmd
                if posix.is_file(guide_lua) then
                    cmd = { (arg and arg[-1]) or "lua", guide_lua, rbin }
                elseif posix.is_file(guide_sh) then
                    cmd = { "sh", guide_sh, rbin }
                else
                    error("CorpusError: tests/guide.lua is required for corpus rendering checks", 0)
                end
                local res = proc.run(cmd, {
                    cwd = root,
                    env = { TAM_GUIDE_SKIP_PAGES = "1" },
                    inherit_env = true,
                    capture = true,
                    timeout = 30,
                })
                if res.code ~= 0 then
                    error("CorpusError: " .. res.stdout .. res.stderr, 0)
                end
            end
            next_state.behavior = behavior_key
        end
    end

    if not stable(root, snap, coverage_tool) then
        error("UnstableInputs: corpus inputs changed while checking", 0)
    end
    for i = 1, #warnings do
        io.stdout:write("Warning: " .. warnings[i] .. "\n")
    end
    local np = 0
    for _ in pairs(pages) do np = np + 1 end
    io.stdout:write(string.format("Corpus: %d pages, %d parsed%s\n",
        np, changed, mode == "check" and string.format(", %d rendered; checks passed.", rendered) or "; indexes current."))
    if #learning.warnings > 0 then
        io.stdout:write(string.format("Learning warnings: %d level sections need migration; see coverage.json.\n",
            #learning.warnings))
    end
    return next_state
end

function M.run(root, mode, reader, fix_glossary, opts)
    root = root and (posix.realpath(root) or posix.abspath(root)) or posix.dirname(posix.abspath(script_dir))
    mode = mode or "build"
    opts = opts or {}
    local glossary = M.load_module("glossary_index")
    local ok, res = pcall(function()
        if mode == "check" then
            local is_tty = posix.C.isatty(0) == 1
            glossary.check_glossary_placement(posix.join(root, "knowledge"), {
                fix = fix_glossary or false,
                interactive = is_tty and not fix_glossary,
                only = opts.only,
            })
        end
        if mode == "build" or mode == "check" then
            progress("updating glossary indexes...")
            glossary.generate_glossary_indexes(posix.join(root, "knowledge"), M.atomic_write)
        end
        local cache_dir = opts.cache_dir or posix.join(root, "build/corpus")
        local lock_path = posix.join(cache_dir, "lock")
        local state_path = posix.join(cache_dir, "state.json")
        return posix.with_flock(lock_path, function()
            local enabled = (os.getenv("CORPUS_CACHE") or "1") ~= "0"
            local state = enabled and read_cache(state_path) or {}
            local coverage = M.load_module("report-component-coverage")
            for attempt = 1, 2 do
                local pok, next_state = pcall(function()
                    local snap = M.snapshot(root, coverage)
                    return M.process(root, mode, state, snap, reader, opts)
                end)
                if pok then
                    if enabled and next_state ~= state then
                        save_cache(state_path, next_state)
                    end
                    return 0
                elseif tostring(next_state):find("UnstableInputs:", 1, true) then
                    state = {}
                    if attempt == 2 then
                        error("CorpusError: inputs kept changing; save your files and retry", 0)
                    end
                else
                    error(next_state, 0)
                end
            end
        end)
    end)
    if not ok then
        local msg = tostring(res):gsub("^CorpusError: ", ""):gsub("^GlossaryPlacementError: ", "")
        io.stderr:write("corpus: " .. msg .. "\n")
        return 1
    end
    return res or 0
end

local function main()
    local opts = cli.parse(arg, {
        flags = { ["fix-glossary"] = true },
        options = { root = true, reader = true, page = true },
    })
    local mode = opts.positional[1]
    if not mode or not ({ build = true, check = true, preview = true, identity = true })[mode] then
        io.stderr:write("Usage: corpus_pipeline.lua <build|check|preview|identity> [--root DIR] [--reader BIN] [--page PAGE] [--fix-glossary]\n")
        os.exit(1)
    end
    local root = opts.root and (posix.realpath(opts.root) or posix.abspath(opts.root)) or posix.dirname(posix.abspath(script_dir))
    if mode == "identity" then
        posix.with_flock(posix.join(root, "build/corpus/lock"), function()
            M.identity(root)
        end)
        os.exit(0)
    end
    local status = M.run(root, mode == "preview" and "build" or mode, opts.reader, opts["fix-glossary"])
    if status ~= 0 or mode ~= "preview" then os.exit(status) end
    local ok, rbin = pcall(M.reader_path, root, opts.reader)
    if not ok then
        io.stderr:write("corpus: " .. tostring(rbin):gsub("^CorpusError: ", "") .. "\n")
        os.exit(1)
    end
    local cmd = { rbin, "show" }
    if opts.page and opts.page ~= "" then cmd[#cmd + 1] = opts.page end
    local r = proc.run(cmd, { env = { TAM_KNOWLEDGE_DIR = posix.join(root, "knowledge") }, inherit_env = true })
    os.exit(r.code >= 0 and r.code or 1)
end

if arg and arg[0] and arg[0]:match("[^/]+$") == "corpus_pipeline.lua" then
    main()
end

return M
