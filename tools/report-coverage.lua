#!/usr/bin/env luajit
-- report-coverage.lua: Print the generated learning coverage/gap report; rebuild with make corpus.
local dir = arg[0]:match("^(.*)/[^/]+$") or "."
package.path = dir .. "/lib/?.lua;" .. package.path

local posix = require("posix")
local json = require("json")
local cli = require("cli")

local root_default = posix.dirname(posix.abspath(dir))
local opts = cli.parse(arg, {
    flags = { warnings = true },
    options = { root = true },
})

local root = opts.root or root_default
local path = posix.join(root, "knowledge/coverage.json")
local text, err = posix.read_file(path)
if not text then
    io.stderr:write(string.format("%s: %s; run make corpus first\n", path, err))
    os.exit(1)
end
local ok, report = pcall(json.decode, text)
if not ok then
    io.stderr:write(string.format("%s: %s; run make corpus first\n", path, report))
    os.exit(1)
end

io.stdout:write("Skill cell                     Pages Paths  Gaps\n")
for i = 1, #report.cells do
    local cell = report.cells[i]
    local g = {}
    if cell.page_gap then g[#g + 1] = "pages" end
    if cell.path_gap then g[#g + 1] = "paths" end
    local gaps = #g > 0 and table.concat(g, ", ") or "none"
    io.stdout:write(string.format("%-30s %5d %5d  %s\n", cell.id, #cell.pages, #cell.paths, gaps))
end
io.stdout:write(string.format("\nUnclassified pages: %d; unmapped pages: %d; anatomy warnings: %d\n",
    #report.unclassified_pages, #report.unmapped_pages, #report.warnings))
local enforced = report.enforced_tracks or {}
io.stdout:write("Enforced parts: " .. (#enforced > 0 and table.concat(enforced, ", ") or "none") .. "\n")
if opts.warnings then
    for i = 1, #report.warnings do
        local w = report.warnings[i]
        io.stdout:write(string.format("%s [%s]: missing %s\n", w.path, w.level, table.concat(w.missing, ", ")))
    end
end
