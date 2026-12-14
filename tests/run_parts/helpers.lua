-- tests/run_parts/helpers.lua: Shared helpers for tests/run.lua integration suite.
local posix = require("tam.posix")
local proc = require("tam.proc")
local re = require("tam.re")

local M = {}

function M.new(ctx)
    local H = {
        TAM = ctx.TAM,
        root = ctx.root,
        here = ctx.here,
        knowledge = ctx.knowledge,
        tmp = ctx.tmp,
        home = ctx.tmp .. "/home",
        config = ctx.tmp .. "/config",
        state = ctx.tmp .. "/state",
        base_env = ctx.base_env,
        EXPECTED_COMMAND_VERSION = ctx.EXPECTED_COMMAND_VERSION,
    }

    function H.fail(msg)
        io.stderr:write("FAIL: " .. tostring(msg) .. "\n")
        error("__TEST_FAIL__", 0)
    end

    function H.pass(msg)
        io.stdout:write("ok - " .. tostring(msg) .. "\n")
        io.stdout:flush()
    end

    function H.env(extra, unset)
        local e = {}
        for k, v in pairs(H.base_env) do e[k] = v end
        if unset then
            for _, k in ipairs(unset) do e[k] = nil end
        end
        if extra then
            for k, v in pairs(extra) do
                if v == false then e[k] = nil else e[k] = v end
            end
        end
        return e
    end

    function H.iso_env(extra, unset)
        local e = H.env({
            HOME = H.home,
            XDG_CONFIG_HOME = H.config,
            XDG_STATE_HOME = H.state,
            TAMLINUX_VERSION = false,
        }, unset)
        if extra then
            for k, v in pairs(extra) do
                if v == false then e[k] = nil else e[k] = v end
            end
        end
        return e
    end

    function H.run(argv, opts)
        opts = opts or {}
        return proc.run(argv, {
            env = opts.env or H.base_env,
            cwd = opts.cwd,
            stdin = opts.stdin,
            capture = true,
            merge_stderr = opts.merge_stderr,
            timeout = opts.timeout or 30,
        })
    end

    function H.tam(args, opts)
        local argv = { H.TAM }
        for i = 1, #args do argv[#argv + 1] = args[i] end
        return H.run(argv, opts)
    end

    function H.iso_tam(args, opts)
        opts = opts or {}
        local o = {
            env = opts.env or H.iso_env(opts.extra_env, opts.unset),
            cwd = opts.cwd,
            stdin = opts.stdin,
            merge_stderr = opts.merge_stderr,
            timeout = opts.timeout,
        }
        return H.tam(args, o)
    end

    function H.assert_ok(res, msg)
        if res.code ~= 0 then
            H.fail((msg or "command failed") .. " (exit " .. tostring(res.code) .. "): " .. (res.stderr ~= "" and res.stderr or res.stdout))
        end
        return res
    end

    function H.assert_fail(res, msg)
        if res.code == 0 then
            H.fail((msg or "expected non-zero exit, got 0") .. "\nstdout: " .. res.stdout)
        end
        return res
    end

    function H.assert_has(haystack, needle, msg)
        if not haystack:find(needle, 1, true) then
            H.fail((msg or ("missing " .. string.format("%q", needle))) .. "\n--- output ---\n" .. haystack:sub(1, 600))
        end
    end

    function H.assert_not_has(haystack, needle, msg)
        if haystack:find(needle, 1, true) then
            H.fail((msg or ("unexpected " .. string.format("%q", needle))) .. "\n--- output ---\n" .. haystack:sub(1, 600))
        end
    end

    function H.assert_re(haystack, pattern, msg, flags)
        if not re.search(pattern, haystack, flags or 0) then
            H.fail((msg or ("did not match " .. pattern)) .. "\n--- output ---\n" .. haystack:sub(1, 600))
        end
    end

    function H.assert_eq(a, b, msg)
        if a ~= b then
            H.fail((msg or "mismatch") .. "\nexpected: " .. tostring(b):sub(1, 300) .. "\ngot:      " .. tostring(a):sub(1, 300))
        end
    end

    function H.line_count(s)
        local n = 0
        for _ in s:gmatch("[^\n]+") do n = n + 1 end
        return n
    end

    function H.trim(s)
        return (s or ""):match("^%s*(.-)%s*$")
    end

    -- Spawn a PTY running tam with given args, feed keys, collect output.
    function H.pty_run(args, opts)
        opts = opts or {}
        local argv = { opts.bin or H.TAM }
        for i = 1, #args do argv[#argv + 1] = args[i] end
        return proc.pty_spawn(argv, {
            rows = opts.rows or 24,
            cols = opts.cols or 80,
            env = opts.env or H.base_env,
            cwd = opts.cwd,
        })
    end

    return H
end

return M
