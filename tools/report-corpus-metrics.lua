#!/usr/bin/env lua5.5
-- Print the corpus metrics table from a build's metrics.json (P08).
--
-- metrics.json is written by build-index (tools/build-index.lua,
-- M.page_metrics) during every corpus build. This tool only formats it:
-- counts are reported, never gated.
--
-- Usage: report-corpus-metrics.lua [PATH]   (default knowledge/metrics.json)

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
local json = require("tam.json")

local M = {}

local COLUMNS = {
    { "section", function(r) return r.name end },
    { "pages", function(r) return r.pages end },
    { "words", function(r) return r.words end },
    { "novice", function(r) return r.novice_words end },
    { "learner", function(r) return r.learner_words end },
    { "expert", function(r) return r.expert_words end },
    { "sandbox", function(r) return r.sandbox_pages end },
    { "quiz", function(r) return r.quiz_pages end },
    { "orphans", function(r) return r.orphan_pages end },
    { "cited", function(r) return r.cited_pages end },
    { "cites", function(r) return r.citations end },
}

function M.format_table(metrics)
    local widths = {}
    for i, col in ipairs(COLUMNS) do widths[i] = #col[1] end
    local rows = {}
    local function render(row)
        local cells = {}
        for i, col in ipairs(COLUMNS) do
            local cell = tostring(col[2](row))
            if #cell > widths[i] then widths[i] = #cell end
            cells[i] = cell
        end
        return cells
    end
    local body = {}
    for i = 1, #metrics.sections do body[#body + 1] = render(metrics.sections[i]) end
    local total = render({ name = "TOTAL", pages = metrics.totals.pages, words = metrics.totals.words,
        novice_words = metrics.totals.novice_words, learner_words = metrics.totals.learner_words,
        expert_words = metrics.totals.expert_words, sandbox_pages = metrics.totals.sandbox_pages,
        quiz_pages = metrics.totals.quiz_pages, orphan_pages = metrics.totals.orphan_pages,
        cited_pages = metrics.totals.cited_pages, citations = metrics.totals.citations })
    local header = {}
    for i, col in ipairs(COLUMNS) do header[i] = col[1] end
    local function line(cells)
        local parts = {}
        for i, cell in ipairs(cells) do
            if i == 1 then parts[i] = cell .. string.rep(" ", widths[i] - #cell)
            else parts[i] = string.rep(" ", widths[i] - #cell) .. cell end
        end
        return table.concat(parts, "  ")
    end
    local out = { line(header) }
    for i = 1, #body do out[#out + 1] = line(body[i]) end
    out[#out + 1] = line(total)
    out[#out + 1] = string.format(
        "Substantive (not glossary/bibliography): %d pages, %d words. " ..
        "Median expert section: %d words (%d on substantive pages, of pages with one). " ..
        "Orphan paths: %d (see metrics.json orphan_paths).",
        metrics.totals.substantive_pages, metrics.totals.substantive_words,
        metrics.totals.median_expert_words, metrics.totals.median_expert_words_substantive,
        #metrics.orphan_paths)
    return table.concat(out, "\n") .. "\n"
end

function M.main(args)
    local path = args[1] or "knowledge/metrics.json"
    local text = posix.read_file(path)
    if not text then
        io.stderr:write("report-corpus-metrics: cannot read " .. path ..
            " (run a corpus build first)\n")
        return 1
    end
    io.stdout:write(M.format_table(json.decode(text)))
    return 0
end

if debug.getinfo(3) == nil and arg and arg[0] and arg[0]:match("[^/]+$") == "report-corpus-metrics.lua" then
    os.exit(M.main(arg))
end

return M
