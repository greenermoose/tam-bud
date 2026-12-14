#!/usr/bin/env luajit
-- guide-essential.lua: Minimal smoke checks for the essential tam-bud corpus.
local here = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
local root = here .. "/.."
package.path = root .. "/tools/lib/?.lua;" .. root .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local proc = require("tam.proc")

local reader = arg[1]
if not reader then
    io.stderr:write("Usage: guide-essential.lua <tam-binary>\n")
    os.exit(1)
end
local knowledge = posix.join(posix.realpath(root) or posix.abspath(root), "knowledge")

local function run_check(args, needle)
    local argv = { reader }
    for i = 1, #args do argv[#argv + 1] = args[i] end
    local r = proc.run(argv, {
        env = { TAM_KNOWLEDGE_DIR = knowledge },
        inherit_env = true,
        capture = true,
    })
    if r.code ~= 0 then
        io.stderr:write("FAIL: " .. table.concat(argv, " ") .. " exited " .. r.code .. "\n" .. r.stderr .. "\n")
        os.exit(1)
    end
    if not r.stdout:lower():find(needle:lower(), 1, true) then
        io.stderr:write(string.format("FAIL: %s missing %q\n", table.concat(argv, " "), needle))
        os.exit(1)
    end
end

run_check({ "hi", "--pipe" }, "welcome")
run_check({ "show", "--pipe" }, "guide")
run_check({ "show", "first-steps", "--pipe" }, "first steps")
run_check({ "search", "first steps", "--pipe" }, "first steps")
