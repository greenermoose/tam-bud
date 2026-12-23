-- Runs a pkexec command so that it can ask for the password on a text console.
local proc = require("tam.proc")

local M = {}

-- pkexec has a text prompt of its own, but it runs as root. Where systemd
-- starts polkit's password helper, polkit then expects an answer from the
-- user, gets one from root, and refuses the right password ("No session for
-- cookie", polkit 128). pkttyagent asks as the user instead. It closes
-- descriptor 3 once polkit knows about it, which ends the $( ). The desktop
-- has a password window, so nothing changes there.
M.script = [[
agent=
trap '[ -z "$agent" ] || kill "$agent" 2>/dev/null' EXIT
trap 'exit 130' INT
trap 'exit 143' HUP TERM
if [ -z "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ] && [ -x /usr/bin/pkttyagent ] && (: </dev/tty) 2>/dev/null; then
    agent=$(/usr/bin/pkttyagent --fallback --process $$ --notify-fd 3 3>&1 >/dev/tty 2>&1 & echo $!)
fi
"$@"
]]

function M.wrap(argv)
    if argv[1] ~= "/usr/bin/pkexec" then return argv end
    local wrapped = { "/bin/sh", "-c", M.script, "sh" }
    for _, item in ipairs(argv) do wrapped[#wrapped + 1] = item end
    return wrapped
end

function M.run(argv)
    return proc.run(M.wrap(argv))
end

return M
