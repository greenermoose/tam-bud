#!/usr/bin/env luajit
-- timer.lua: Measure and display execution time for build chain commands.
local dir = arg[0]:match("^(.*)/[^/]+$") or "."
package.path = dir .. "/lib/?.lua;" .. dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local proc = require("tam.proc")

local TIMING_FILE = "build/.timings"

local function reset_timer()
    if posix.is_file(TIMING_FILE) then
        posix.unlink(TIMING_FILE)
    end
end

local function print_summary()
    local text = posix.read_file(TIMING_FILE)
    if not text or text == "" then return end
    local rows = {}
    local total = 0.0
    local max_label = 35
    for line in text:gmatch("[^\n]+") do
        local label, sec_str = line:match("^([^\t]+)\t([^\t]+)")
        local sec = tonumber(sec_str)
        if label and sec then
            total = total + sec
            rows[#rows + 1] = { label, sec }
            if #label > max_label then max_label = #label end
        end
    end
    if #rows == 0 then return end
    local width = max_label + 12
    local bar = string.rep("=", width)
    local dash = string.rep("-", width)
    local header = "Build & Test Timing Summary"
    local pad_l = math.floor((width - #header) / 2)
    io.stdout:write("\n" .. bar .. "\n")
    io.stdout:write(string.rep(" ", pad_l) .. header .. "\n")
    io.stdout:write(bar .. "\n")
    for i = 1, #rows do
        local label, sec = rows[i][1], rows[i][2]
        io.stdout:write(string.format("  %-" .. max_label .. "s  %6.2fs\n", label, sec))
    end
    io.stdout:write(dash .. "\n")
    io.stdout:write(string.format("  %-" .. max_label .. "s  %6.2fs\n", "Total", total))
    io.stdout:write(bar .. "\n\n")
    io.stdout:flush()
end

local function run_command(label, cmd)
    local cmd_str = table.concat(cmd, " ")
    io.stdout:write(string.format("\n==> [start] %s: %s\n", label, cmd_str))
    io.stdout:flush()
    local t0 = posix.monotonic()
    local res = proc.run(cmd)
    local dt = posix.monotonic() - t0
    local status = res.code == 0 and "done" or string.format("failed (%d)", res.code)
    io.stdout:write(string.format("==> [%s]  %s (%.2fs)\n\n", status, label, dt))
    io.stdout:flush()
    pcall(function()
        posix.makedirs(posix.dirname(TIMING_FILE))
        local f = io.open(TIMING_FILE, "a")
        if f then
            f:write(string.format("%s\t%.2f\t%s\n", label, dt, cmd_str))
            f:close()
        end
    end)
    os.exit(res.code >= 0 and res.code or 1)
end

local action = arg[1]
if not action then
    io.stdout:write(string.format("Usage: %s run <label> <cmd...> | summary | reset\n", arg[0]))
    os.exit(1)
end

if action == "session" then
    reset_timer()
    local started = posix.monotonic()
    local cmd = {}
    for i = 2, #arg do cmd[#cmd + 1] = arg[i] end
    local res = proc.run(cmd)
    print_summary()
    io.stdout:write(string.format("Automated build/check wall time: %.2fs\n", posix.monotonic() - started))
    io.stdout:flush()
    os.exit(res.code >= 0 and res.code or 1)
elseif action == "run" then
    if #arg < 3 then
        io.stdout:write(string.format("Usage: %s run <label> <cmd...>\n", arg[0]))
        os.exit(1)
    end
    local cmd = {}
    for i = 3, #arg do cmd[#cmd + 1] = arg[i] end
    run_command(arg[2], cmd)
elseif action == "summary" then
    print_summary()
elseif action == "reset" then
    reset_timer()
else
    io.stdout:write("Unknown action: " .. action .. "\n")
    os.exit(1)
end
