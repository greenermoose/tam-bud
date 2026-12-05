local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;" .. package.path
local layout = require("tam_grow.layout")
local S = T.suite("Grow layout")

local function run(argv, opts)
    local result = P.run(argv, opts)
    T.eq(result.code, 0, result.stderr)
    return result.stdout
end

local function file(path, bytes, mode)
    run({ "mkdir", "-p", path:match("^(.*)/[^/]+$") })
    P.write(path, bytes)
    run({ "chmod", mode or "644", path })
end

local function python_render(bin, current)
    return P.run({ "python3", "-B", "-c", [[
from pathlib import Path
from sys import argv
from layout import render_commands
render_commands(Path(argv[1]), argv[2])
]], bin, current }, { env = { PYTHONPATH = "grow" } })
end

S.test("the packaged Lua launcher resolves the installed desktop battery", function()
    T.with_tempdir(function(root)
        local launcher = [=[#!/usr/bin/env luajit
local directory = arg[0]:match("^(.*)/[^/]+$")
local candidates = {
    os.getenv("TAMLINUX_DESKTOP_TEST") or "",
    directory and directory .. "/../../../tests/test-battery" or "",
    directory and directory .. "/../share/tamlinux/desktop/test-battery" or "",
}
for _, path in ipairs(candidates) do
    local stream = io.open(path, "r")
    if stream then
        io.write(stream:read("*a"))
        stream:close()
        os.exit(0)
    end
end
os.exit(1)
]=]
        local current = root .. "/runtime"
        local python_bin, lua_bin = root .. "/python-bin", root .. "/lua-bin"
        file(python_bin .. "/tam-desktop-test", launcher, "755")
        file(lua_bin .. "/tam-desktop-test", launcher, "755")
        file(current .. "/share/tamlinux/desktop/test-battery", "installed battery\n")
        local result = python_render(python_bin, current)
        T.eq(result.code, 0, result.stderr)
        layout.render_commands(lua_bin, current)
        local path = lua_bin .. "/tam-desktop-test"
        local rendered = P.read(path)
        T.eq(P.read(python_bin .. "/tam-desktop-test"), rendered)
        T.eq(rendered:find("../../../tests", 1, true), nil)
        T.eq(rendered:find("../share", 1, true), nil)
        T.eq(run({ path }, { cwd = "/" }), "installed battery\n")
    end)
end)

S.test("the installed launcher guard still rejects an unknown relative data path", function()
    T.with_tempdir(function(root)
        file(root .. "/tam-desktop-test", '#!/usr/bin/env luajit\nprint("../share/tamlinux/unknown")\n', "755")
        local expected = "Unmapped relative product data path in tam-desktop-test"
        local result = python_render(root, layout.current)
        T.eq(result.code, 1)
        T.contains(result.stderr, expected)
        local ok, message = pcall(layout.render_commands, root)
        T.eq(ok, false)
        T.contains(message, expected)
    end)
end)

S.test("relocating component units preserves a pre-existing target drop-in", function()
    T.with_tempdir(function(root)
        local units = root .. "/usr/lib/systemd/user/"
        local dropin = units .. "session.target.d/50-tamlinux-services.conf"
        local component = root .. layout.current .. "/share/systemd/user/agent.service"
        local unit = "[Install]\nWantedBy=ignored.target\nWantedBy=\nWantedBy=session.target\n"
        file(component, unit)
        file(dropin, "[Unit]\nWants=first.service\n")
        T.eq(layout.adopt_component_units(root), { "agent.service" })
        T.eq(P.read(units .. "agent.service"), unit)
        T.eq(P.read(dropin), "[Unit]\nWants=agent.service first.service\n")
        T.eq(P.run({ "test", "-e", component }).code, 1)
        T.eq(P.run({ "test", "-e", units .. "ignored.target.d" }).code, 1)
    end)
end)

S.test("staging rejects protected roots through a directory link", function()
    T.with_tempdir(function(root)
        run({ "ln", "-s", "/usr", root .. "/system" })
        local ok, message = pcall(layout.staging_root, layout.current, root .. "/system/new")
        T.eq(ok, false)
        T.contains(message, "outside the system installation")
        T.eq(layout.staging_root(layout.current, root .. "/new"), root .. "/new")
    end)
end)

return S
