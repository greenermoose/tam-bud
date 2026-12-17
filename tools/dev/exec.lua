-- dev/exec.lua: Streaming process runner and git/make wrappers for tools/dev.lua.
-- May require: ffi, bit, posix, proc, dev.util, dev.context.
-- Process results: { code, returncode, stdout, stderr }; streaming merges stderr
-- into stdout and sets stderr = nil.

local ffi = require("ffi")
local bit = require("bit")
local posix = require("tam.posix")
local proc = require("tam.proc")
local util = require("dev.util")
local context = require("dev.context")

local C = posix.C
local trim = util.trim

local M = {}

local function make_c_strarray(list)
    local n = #list
    local arr = ffi.new("char*[?]", n + 1)
    local keep = {}
    for i = 1, n do
        local s = tostring(list[i])
        local buf = ffi.new("char[?]", #s + 1)
        ffi.copy(buf, s)
        keep[i] = buf
        arr[i - 1] = buf
    end
    arr[n] = nil
    return arr, keep
end

local function make_envp(env_tbl)
    local list = {}
    for k, v in pairs(env_tbl) do
        if v ~= nil then
            list[#list + 1] = tostring(k) .. "=" .. tostring(v)
        end
    end
    return make_c_strarray(list)
end

local function decode_wait_status(st)
    local sig = bit.band(st, 0x7f)
    if sig == 0 then
        return bit.rshift(bit.band(st, 0xff00), 8)
    end
    return -sig
end

local function run_streaming(argv, env, cwd)
    local p = ffi.new("int[2]")
    assert(C.pipe(p) == 0, "pipe failed")
    local pid = C.fork()
    if pid < 0 then
        C.close(p[0]); C.close(p[1])
        error("fork failed: " .. posix.strerror())
    elseif pid == 0 then
        C.close(p[0])
        C.dup2(p[1], 1)
        C.dup2(p[1], 2)
        C.close(p[1])
        if cwd and C.chdir(cwd) ~= 0 then C._exit(127) end
        local cargv, keep_argv = make_c_strarray(argv)
        if env then
            local cenvp, keep_envp = make_envp(env)
            if argv[1]:find("/", 1, true) then
                C.execve(argv[1], cargv, cenvp)
            else
                local path_str = env.PATH or "/usr/bin:/bin"
                for dir in path_str:gmatch("[^:]+") do
                    C.execve(dir .. "/" .. argv[1], cargv, cenvp)
                end
            end
            local _ = keep_envp
        else
            if argv[1]:find("/", 1, true) then
                C.execv(argv[1], cargv)
            else
                C.execvp(argv[1], cargv)
            end
        end
        local _ = keep_argv
        C._exit(127)
    end
    C.close(p[1])
    local chunks = {}
    local buf = ffi.new("char[8192]")
    while true do
        local n = tonumber(C.read(p[0], buf, 8192))
        if n > 0 then
            local s = ffi.string(buf, n)
            io.stdout:write(s)
            io.stdout:flush()
            chunks[#chunks + 1] = s
        elseif n == 0 then
            break
        elseif ffi.errno() ~= posix.EINTR then
            break
        end
    end
    C.close(p[0])
    local st = ffi.new("int[1]")
    while C.waitpid(pid, st, 0) < 0 and ffi.errno() == posix.EINTR do end
    local code = decode_wait_status(st[0])
    return {
        code = code,
        returncode = code,
        stdout = table.concat(chunks),
        stderr = nil,
    }
end

function M.clean_make_env(extra)
    local env = posix.environ()
    env.MAKEFLAGS = nil
    env.MFLAGS = nil
    env.MAKELEVEL = nil
    env.SKIP_COVERAGE_CHECK = nil
    env.SKIP_UNIT_TESTS = nil
    if extra then
        for k, v in pairs(extra) do
            env[k] = v
        end
    end
    return env
end

local NETWORK_GIT_CMDS = { push = true, fetch = true, ["ls-remote"] = true }

function M.run_git(root, ...)
    local raw_args = { ... }
    local check = true
    if #raw_args > 0 and type(raw_args[#raw_args]) == "table" then
        local opts = table.remove(raw_args)
        if opts.check ~= nil then check = opts.check end
    end
    local argv = { "git", "-C", tostring(root) }
    for i = 1, #raw_args do argv[#argv + 1] = tostring(raw_args[i]) end
    local start = posix.monotonic()
    local res = proc.run(argv, { capture = true })
    local seconds = posix.monotonic() - start
    if NETWORK_GIT_CMDS[raw_args[1]] then
        context.NETWORK_SECONDS = context.NETWORK_SECONDS + seconds
    else
        context.WORK_SECONDS = context.WORK_SECONDS + seconds
    end
    res.returncode = res.code
    if check and res.code ~= 0 then
        local detail = trim((res.stderr ~= "" and res.stderr) or res.stdout)
        context.dev_error("git " .. table.concat(raw_args, " ") .. " failed: " .. detail)
    end
    return res
end

function M.run_make(root, ...)
    local raw_args = { ... }
    local stream = false
    if #raw_args > 0 and type(raw_args[#raw_args]) == "table" then
        local opts = table.remove(raw_args)
        if opts.stream ~= nil then stream = opts.stream end
    end
    local cmd = { "make", "-C", tostring(root), "--no-print-directory" }
    for i = 1, #raw_args do cmd[#cmd + 1] = tostring(raw_args[i]) end
    local env = M.clean_make_env()
    local start = posix.monotonic()
    local res
    if not stream then
        res = proc.run(cmd, { capture = true, merge_stderr = true, env = env })
        res.returncode = res.code
    else
        res = run_streaming(cmd, env)
    end
    context.WORK_SECONDS = context.WORK_SECONDS + (posix.monotonic() - start)
    return res
end

return M
