-- Compatibility entry point for the corpus and tooling suites.
local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]+$") or "."
local vendor = here .. "/../../tests/vendor"
local home = os.getenv("HOME") or ""
local libtam = here .. "/../../../libtam/lua/?.lua;"
    .. (home ~= "" and (home .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua"
package.path = vendor .. "/?/init.lua;" .. vendor .. "/?.lua;" .. libtam .. ";" .. package.path
local test = require("tam_test")
if ... ~= "test" then
    package.loaded.test = test
    os.exit(test.main(arg))
end
return test
