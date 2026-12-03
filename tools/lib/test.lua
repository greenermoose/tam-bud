-- test.lua: Fast, zero-dependency LuaJIT unit test harness.
local _self_dir = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
package.path = _self_dir .. "/?.lua;" .. package.path
local posix = require("posix")

local M = {}

local function deep_eq(a, b, seen)
    if a == b then return true end
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return false end
    seen = seen or {}
    if seen[a] == b then return true end
    seen[a] = b
    for k, v in pairs(a) do
        if not deep_eq(v, b[k], seen) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

local function fmt_val(v, depth)
    depth = depth or 0
    local tv = type(v)
    if tv == "string" then return string.format("%q", v) end
    if tv ~= "table" or depth > 3 then return tostring(v) end
    local parts = {}
    local is_arr = true
    local n = #v
    for k in pairs(v) do
        if type(k) ~= "number" or k < 1 or k > n or math.floor(k) ~= k then
            is_arr = false; break
        end
    end
    if is_arr and n > 0 then
        for i = 1, n do parts[i] = fmt_val(v[i], depth + 1) end
        return "[" .. table.concat(parts, ", ") .. "]"
    else
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
        for i = 1, #keys do
            local k = keys[i]
            parts[i] = tostring(k) .. "=" .. fmt_val(v[k], depth + 1)
        end
        return "{" .. table.concat(parts, ", ") .. "}"
    end
end

function M.eq(actual, expected, msg)
    if not deep_eq(actual, expected) then
        error((msg and (msg .. ": ") or "") ..
            "expected " .. fmt_val(expected) .. ", got " .. fmt_val(actual), 2)
    end
end

function M.neq(actual, unexpected, msg)
    if deep_eq(actual, unexpected) then
        error((msg and (msg .. ": ") or "") ..
            "expected value different from " .. fmt_val(unexpected), 2)
    end
end

function M.ok(cond, msg)
    if not cond then
        error(msg or "assertion failed (expected truthy)", 2)
    end
end

function M.is_false(cond, msg)
    if cond then
        error(msg or ("assertion failed (expected falsy, got " .. fmt_val(cond) .. ")"), 2)
    end
end

function M.contains(haystack, needle, msg)
    if type(haystack) == "string" then
        if not haystack:find(needle, 1, true) then
            error((msg and (msg .. ": ") or "") ..
                string.format("expected %q to contain %q", haystack, needle), 2)
        end
    elseif type(haystack) == "table" then
        for _, v in pairs(haystack) do
            if deep_eq(v, needle) then return end
        end
        error((msg and (msg .. ": ") or "") ..
            "expected table " .. fmt_val(haystack) .. " to contain " .. fmt_val(needle), 2)
    else
        error("contains: unsupported haystack type " .. type(haystack), 2)
    end
end

function M.not_contains(haystack, needle, msg)
    if type(haystack) == "string" then
        if haystack:find(needle, 1, true) then
            error((msg and (msg .. ": ") or "") ..
                string.format("expected %q NOT to contain %q", haystack, needle), 2)
        end
    elseif type(haystack) == "table" then
        for _, v in pairs(haystack) do
            if deep_eq(v, needle) then
                error((msg and (msg .. ": ") or "") ..
                    "expected table NOT to contain " .. fmt_val(needle), 2)
            end
        end
    end
end

function M.match(str, pattern, msg)
    if type(str) ~= "string" or not str:match(pattern) then
        error((msg and (msg .. ": ") or "") ..
            string.format("expected %q to match %q", tostring(str), pattern), 2)
    end
end

function M.raises(fn, pattern, msg)
    local ok, err = pcall(fn)
    if ok then
        error((msg and (msg .. ": ") or "") .. "expected error, but call succeeded", 2)
    end
    local es = tostring(err)
    if pattern and not es:find(pattern, 1, true) and not es:match(pattern) then
        error((msg and (msg .. ": ") or "") ..
            string.format("error %q did not match %q", es, pattern), 2)
    end
    return err
end

function M.with_tempdir(fn, prefix)
    local dir = assert(posix.mkdtemp(prefix or "tam-test-"))
    local ok, res = pcall(fn, dir)
    posix.rmtree(dir)
    if not ok then error(res, 0) end
    return res
end

function M.with_patch(tbl, key, new_val, fn)
    local old = tbl[key]
    tbl[key] = new_val
    local ok, res = pcall(fn)
    tbl[key] = old
    if not ok then error(res, 0) end
    return res
end

-- Suite builder
function M.suite(name)
    local cases = {}
    local S = { name = name, cases = cases }

    function S.test(cname, fn)
        cases[#cases + 1] = { name = cname, fn = fn }
    end

    function S.run(opts)
        opts = opts or {}
        local quiet = opts.quiet
        local verbose = opts.verbose
        local filter = opts.filter
        local t0 = posix.monotonic()
        local passed, failed, skipped = 0, 0, 0
        local failures = {}

        for i = 1, #cases do
            local c = cases[i]
            if not filter or c.name:find(filter, 1, true) then
                local ok, err = xpcall(c.fn, debug.traceback)
                if ok then
                    passed = passed + 1
                    if verbose then
                        io.stdout:write(string.format("ok - %s :: %s\n", name, c.name))
                    end
                elseif tostring(err):find("SKIP:", 1, true) then
                    skipped = skipped + 1
                    if verbose then
                        io.stdout:write(string.format("skip - %s :: %s\n", name, c.name))
                    end
                else
                    failed = failed + 1
                    failures[#failures + 1] = { name = c.name, err = tostring(err) }
                    io.stderr:write(string.format("FAIL: %s :: %s\n%s\n", name, c.name, tostring(err)))
                end
            end
        end

        local dt = posix.monotonic() - t0
        if not quiet or failed > 0 then
            io.stdout:write(string.format("%s: %d passed, %d failed%s (%.3fs)\n",
                name, passed, failed,
                skipped > 0 and (", " .. skipped .. " skipped") or "", dt))
        end
        return failed == 0, passed, failed, skipped
    end

    return S
end

function M.skip(reason)
    error("SKIP: " .. (reason or ""))
end

-- Run multiple test files from CLI: luajit tools/lib/test.lua [-q|-v] file1.lua file2.lua ...
function M.main(argv)
    local quiet, verbose = false, false
    local files = {}
    for i = 1, #argv do
        local a = argv[i]
        if a == "-q" or a == "--quiet" then quiet = true
        elseif a == "-v" or a == "--verbose" then verbose = true
        else files[#files + 1] = a end
    end
    local t0 = posix.monotonic()
    local total_p, total_f, total_s = 0, 0, 0
    for i = 1, #files do
        local chunk, err = loadfile(files[i])
        if not chunk then
            io.stderr:write("LOAD ERROR in " .. files[i] .. ": " .. tostring(err) .. "\n")
            os.exit(1)
        end
        local suite = chunk()
        if type(suite) == "table" and suite.run then
            local _, p, f, s = suite.run({ quiet = quiet, verbose = verbose })
            total_p = total_p + p
            total_f = total_f + f
            total_s = total_s + s
        end
    end
    local dt = posix.monotonic() - t0
    io.stdout:write(string.format("Ran %d tests in %.3fs (%s)\n",
        total_p + total_f, dt, total_f == 0 and "OK" or (total_f .. " FAILED")))
    os.exit(total_f == 0 and 0 or 1)
end

-- If invoked directly as a runner script
if arg and arg[0] and arg[0]:match("test%.lua$") and not package.loaded["test"] then
    package.loaded["test"] = M
    M.main(arg)
end

return M
