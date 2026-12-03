#!/usr/bin/env luajit
local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]+$") or "."
package.path = here .. "/vendor/?/init.lua;" .. here .. "/vendor/?.lua;" .. package.path
local T = require("tam_test")
local P = require("tam_test.process")

local renderer = arg[1] or "build/tam"
local dir = P.run({ "realpath", here .. "/render" })
T.eq(dir.code, 0, dir.stderr)
local fixtures = dir.stdout:gsub("\n$", "")
local pages = P.run({ "find", fixtures, "-maxdepth", "1", "-name", "*.html", "-print0" })
T.eq(pages.code, 0, pages.stderr)
local names = {}
for path in pages.stdout:gmatch("([^%z]+)%z") do names[#names + 1] = path:match("/([^/]+)%.html$") end
table.sort(names)
T.ok(#names > 0, "no renderer fixture pages")

local suite = T.suite("render")
for _, name in ipairs(names) do
    suite.test(name, function()
        local output = P.run({ renderer, "show", "--pipe", name }, { env = { TAM_KNOWLEDGE_DIR = fixtures } })
        T.eq(output.code, 0, output.stderr)
        local golden = fixtures .. "/" .. name .. ".txt"
        if os.getenv("UPDATE") == "1" then
            P.write(golden, output.stdout)
        elseif P.read(golden) ~= output.stdout then
            local diff = P.run({ "diff", "-u", golden, "-" }, { stdin = output.stdout })
            error(diff.stdout .. diff.stderr, 0)
        end
    end)
end
local ok = suite.run()
os.exit(ok and 0 or 1)
