-- Compatibility entry point for the corpus and tooling suites.
local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]+$") or "."
local vendor = here .. "/../../tests/vendor"
package.path = vendor .. "/?/init.lua;" .. vendor .. "/?.lua;" .. package.path
local test = require("tam_test")
if ... ~= "test" then
    package.loaded.test = test
    os.exit(test.main(arg))
end
return test
