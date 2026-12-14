-- Identity follows the active cultivar; ownership falls back to native tools.
local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/../tools/lib/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local proc = require("tam.proc")
local T = require("test")

local REPO = assert(posix.realpath(script_dir .. "/.."))
local BIN = posix.realpath(os.getenv("TAM_TEST_BIN") or (REPO .. "/build/tam"))
    or posix.abspath(os.getenv("TAM_TEST_BIN") or (REPO .. "/build/tam"))

local S = T.suite("test_bundle_identity")

S.test("test_cultivar_command_ignores_stale_per_user_version", function()
    T.with_tempdir(function(root)
        assert(posix.makedirs(root .. "/bin"))
        assert(posix.copy_file(BIN, root .. "/bin/tam", true))
        local config = root .. "/config/tamlinux"
        assert(posix.makedirs(config))
        assert(posix.write_file(config .. "/version", "0.1.0\n"))
        assert(posix.write_file(config .. "/cultivar", "Stale\n"))
        assert(posix.write_file(root .. "/VERSION", "1.2.3-dev\n"))
        local cultivar = root .. "/share/tamlinux/cultivar"
        assert(posix.makedirs(posix.dirname(cultivar)))
        assert(posix.write_file(cultivar, "CultivarName\n"))

        local env = {
            XDG_CONFIG_HOME = root .. "/config",
            TAMLINUX_VERSION = "0.0.0",
        }
        local output = proc.run({ root .. "/bin/tam", "--version" }, {
            env = env,
            inherit_env = true,
            capture = true,
            check = true,
        }).stdout
        T.contains(output, "Tamlinux cultivar CultivarName 1.2.3-dev")
        T.not_contains(output, "Stale")

        assert(posix.write_file(root .. "/VERSION", "bad version!\n"))
        output = proc.run({ root .. "/bin/tam", "--version" }, {
            env = env,
            inherit_env = true,
            capture = true,
            check = true,
        }).stdout
        T.contains(output, "Stale 0.1.0")
    end)
end)

S.test("test_where_uses_cultivar_manifest_then_native_and_passes_paths_as_arguments", function()
    T.with_tempdir(function(root)
        local marker = root .. "/native-called"
        local state = root .. "/state"
        local manifests = state .. "/manifests"
        assert(posix.makedirs(manifests))
        local digest = string.rep("a", 64)
        assert(posix.write_file(state .. "/active.json", string.format('{"current": "%s"}\n', digest)))
        assert(posix.write_file(manifests .. "/" .. digest .. ".json", '{"files": {"usr/bin/tam-owned": [493, "0"]}}\n'))
        local native = root .. "/pacman"
        assert(posix.write_file(native, '#!/bin/sh\nprintf "%s\\n" "$3"\n: > "' .. marker .. '"\n'))
        assert(posix.chmod(native, tonumber("755", 8)))

        local env = {
            PATH = root,
            TAM_STATE_DIR = state,
        }
        local output = proc.run({ BIN, "where", "/usr/bin/tam-owned" }, {
            env = env,
            inherit_env = true,
            capture = true,
            check = true,
        }).stdout
        T.contains(output, "/usr/bin/tam-owned is owned by tamlinux ")
        T.is_false(posix.exists(marker))

        local path = "a file; touch should-not-run"
        output = proc.run({ BIN, "where", path }, {
            env = env,
            inherit_env = true,
            capture = true,
            check = true,
        }).stdout
        T.eq(output, path .. "\n")
        T.ok(posix.exists(marker))
    end)
end)

if arg and arg[0] and arg[0]:match("test_bundle_identity%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
