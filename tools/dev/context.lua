-- dev/context.lua: Shared error type, timing counters, and prompt reader.
-- May require: posix.
-- Owns the single mutable timer state (WORK_SECONDS, NETWORK_SECONDS, PROMPT_SECONDS).

local posix = require("tam.posix")

local M = {}

M.WORK_SECONDS = 0.0
M.NETWORK_SECONDS = 0.0
M.PROMPT_SECONDS = 0.0

function M.reset_timers()
    M.WORK_SECONDS = 0.0
    M.NETWORK_SECONDS = 0.0
    M.PROMPT_SECONDS = 0.0
end

local DevError_mt = {
    __tostring = function(self)
        return self.message
    end,
}
M.DevError = DevError_mt

function M.dev_error(msg)
    error(setmetatable({ is_dev_error = true, message = tostring(msg) }, DevError_mt), 0)
end

function M.is_dev_error(err)
    return type(err) == "table" and err.is_dev_error == true
end

function M.read_answer(message)
    local start = posix.monotonic()
    io.stdout:write(message or "")
    io.stdout:flush()
    local line = io.stdin:read("*l")
    M.PROMPT_SECONDS = M.PROMPT_SECONDS + (posix.monotonic() - start)
    if line == nil then
        M.dev_error("unexpected EOF while reading prompt.")
    end
    return line
end

return M
