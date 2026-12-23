local T = require("tam_test")
package.path = "grow/lua/?.lua;../libtam/lua/?.lua;"
    .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local proc = require("tam.proc")
local elevate = require("tam_grow.elevate")
local S = T.suite("Grow administrator approval")

S.test("test_only_pkexec_commands_are_wrapped", function()
    local plain = { "/usr/bin/pacman", "-S", "mesa" }
    T.eq(elevate.wrap(plain), plain)
    T.eq(elevate.wrap({ "/usr/bin/pkexec", "/usr/bin/pacman", "a b" }),
        { "/bin/sh", "-c", elevate.script, "sh", "/usr/bin/pkexec", "/usr/bin/pacman", "a b" })
end)

S.test("test_the_wrapper_keeps_arguments_and_the_exit_status", function()
    -- With a desktop, the wrapper starts no prompt and only runs the command.
    local env = { PATH = "/usr/bin:/bin", DISPLAY = ":test" }
    local res = proc.run({ "/bin/sh", "-c", elevate.script, "sh", "/bin/sh", "-c",
        'printf "%s|" "$@"; exit 7', "sh", "a b", "$c", "" }, { env = env, capture = true })
    T.eq(res.stdout, "a b|$c||")
    T.eq(res.code, 7)
end)

S.test("test_the_prompt_is_registered_before_pkexec_and_stopped_after", function()
    T.contains(elevate.script, "--fallback --process $$ --notify-fd 3 3>&1")
    T.contains(elevate.script, 'kill "$agent"')
    local agent = assert(elevate.script:find("/usr/bin/pkttyagent --fallback", 1, true))
    assert(agent < assert(elevate.script:find('\n"$@"\n', 1, true)))
end)

return S
