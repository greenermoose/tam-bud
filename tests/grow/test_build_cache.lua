local T = require("tam_test")
local P = require("tam_test.process")
package.path = "tools/lib/?.lua;" .. package.path
local json = require("json")
local S = T.suite("Grow build cache")

local function run(argv, opts)
    local result = P.run(argv, opts)
    T.eq(result.code, 0, result.stderr)
    return result.stdout
end

local function probe(...)
    return json.decode(run({ "python3", "-B", "tests/grow/build_cache_probe.py", ... },
        { env = { PYTHONPATH = "grow" } }))
end

S.test("cache hits skip the builder and prune stale entries", function()
    T.with_tempdir(function(dir)
        local root = dir .. "/cache"
        local function cache(...) return probe("cache", root, ...) end
        local first = cache("tam", "key1", "v1")
        T.eq(first.hit, false)
        T.eq(first.calls, { "v1" })
        local again = cache("tam", "key1", "v1-rebuilt")
        T.eq(again.hit, true)
        T.eq(again.path, first.path)
        T.eq(again.calls, {})
        T.eq(P.read(again.path .. "/usr/bin/demo"), "v1")
        P.sleep(0.01)
        local second = cache("tam", "key2", "v2")
        T.eq(second.hit, false)
        P.sleep(0.01)
        local third = cache("tam", "key3", "v3")
        T.eq(third.hit, false)
        T.eq(P.run({ "test", "-e", first.path }).code, 1)
        run({ "test", "-d", second.path })
        run({ "test", "-d", third.path })
        local edit = cache("tam-edit", "ekey", "edit")
        local grid = cache("tam-grid", "dkey", "data")
        T.eq(edit.hit, false)
        T.eq(grid.hit, false)
        T.eq(cache("tam", "key3", "v3").hit, true)
        run({ "test", "-d", edit.path })
        run({ "test", "-d", grid.path })
    end)
end)

S.test("tree clones merge and reject collisions", function()
    T.with_tempdir(function(dir)
        local first, second, stage = dir .. "/c1", dir .. "/c2", dir .. "/stage"
        run({ "mkdir", "-p", first .. "/usr/bin", second .. "/usr/bin", stage })
        P.write(first .. "/usr/bin/a", "alpha")
        P.write(second .. "/usr/bin/b", "beta")
        run({ "chmod", "755", first .. "/usr/bin/a" })
        T.eq(probe("clone", first, stage).error, nil)
        T.eq(probe("clone", second, stage).error, nil)
        T.eq(P.read(stage .. "/usr/bin/a"), "alpha")
        T.eq(P.read(stage .. "/usr/bin/b"), "beta")
        T.eq(run({ "stat", "-c", "%a", stage .. "/usr/bin/a" }), "755\n")
        T.contains(probe("clone", first, stage).error, "collision")
    end)
end)

return S
