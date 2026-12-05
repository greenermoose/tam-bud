local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;" .. package.path
local json = require("json")
local manifest = require("tam_grow.manifest")
local verify = require("tam_grow.verify")
local S = T.suite("Grow component user units")

local function run(argv)
    local r = P.run(argv)
    T.eq(r.code, 0, r.stderr)
    return r.stdout
end
local function probe(action, root, scope)
    local args = { "python3", "-B", "tests/grow/units_probe.py", action, root }
    args[6] = scope
    local r = P.run(args, { env = { PYTHONPATH = "grow" } })
    T.eq(r.code, 0, r.stderr)
    local result = json.decode(r.stdout)
    if action == "verify" then
        T.eq(verify.unit_problems(root, { files = manifest.inventory(root) }, scope == "foreign"), result.problems)
    end
    return result
end
local function file(path, data, mode)
    run({ "mkdir", "-p", path:match("^(.*)/[^/]+$") })
    P.write(path, data)
    run({ "chmod", mode or "644", path })
end

local PAYLOAD = probe("payload", "/").path
local UNITS = "usr/lib/systemd/user/"
local DROPIN = UNITS .. "tam-pane-session.target.d/50-tamlinux-services.conf"
local POLKIT = "[Unit]\nDescription=agent\n\n[Service]\nExecStart=/" .. PAYLOAD
    .. "/bin/tam-ring-polkit\n\n[Install]\nWantedBy=tam-pane-session.target\n"

-- A stage as build.py leaves it after merging tam-stem and tam-ring.
local function stage(fn)
    T.with_tempdir(function(root)
        file(root .. "/" .. UNITS .. "tam-pane-session.target", "[Unit]\nDescription=session\n")
        file(root .. "/" .. PAYLOAD .. "/bin/tam-ring-polkit", "#!/bin/sh\n", "755")
        file(root .. "/" .. PAYLOAD .. "/share/systemd/user/tam-ring-polkit.service", POLKIT)
        fn(root)
    end)
end

S.test("a component unit moves to systemd's user unit directory", function()
    stage(function(root)
        local r = probe("adopt", root)
        T.eq(r.error, nil)
        T.eq(r.adopted[1], "tam-ring-polkit.service")
        T.eq(r.files[UNITS .. "tam-ring-polkit.service"], POLKIT)
        T.eq(r.files[PAYLOAD .. "/share/systemd/user/tam-ring-polkit.service"], nil)
        T.eq(P.run({ "test", "-e", root .. "/" .. PAYLOAD .. "/share/systemd" }).code, 1)
    end)
end)

S.test("WantedBy becomes a Wants drop-in on the target", function()
    stage(function(root)
        T.eq(probe("adopt", root).files[DROPIN], "[Unit]\nWants=tam-ring-polkit.service\n")
    end)
end)

S.test("an existing Tamlinux drop-in keeps tam-stem's units", function()
    stage(function(root)
        file(root .. "/" .. DROPIN, "[Unit]\nWants=tam-crash-watch.service\n")
        T.eq(probe("adopt", root).files[DROPIN],
            "[Unit]\nWants=tam-crash-watch.service tam-ring-polkit.service\n")
    end)
end)

S.test("two components staging one unit name is refused", function()
    stage(function(root)
        file(root .. "/" .. UNITS .. "tam-ring-polkit.service", POLKIT)
        T.contains(probe("adopt", root).error, "Two components stage user unit tam-ring-polkit.service")
    end)
end)

S.test("no component units leaves the stage alone", function()
    T.with_tempdir(function(root)
        file(root .. "/" .. UNITS .. "tam-pane-session.target", "[Unit]\n")
        local r = probe("adopt", root)
        T.eq(#r.adopted, 0)
        T.eq(r.files[DROPIN], nil)
    end)
end)

S.test("verify passes adopted units", function()
    stage(function(root)
        probe("adopt", root)
        T.eq(#probe("verify", root, "foreign").problems, 0)
    end)
end)

S.test("verify reports a unit left under the cultivar prefix", function()
    stage(function(root)
        T.contains(probe("verify", root, "local").problems[1], "outside systemd's search path")
    end)
end)

S.test("verify reports a unit starting a missing cultivar program", function()
    T.with_tempdir(function(root)
        file(root .. "/" .. UNITS .. "tam-ring-polkit.service", POLKIT)
        T.contains(probe("verify", root, "local").problems[1],
            "tam-ring-polkit.service runs a missing program: /" .. PAYLOAD .. "/bin/tam-ring-polkit")
    end)
end)

S.test("verify checks rootstock programs only on a live check", function()
    T.with_tempdir(function(root)
        file(root .. "/" .. UNITS .. "tam-ring-polkit.service",
            "[Service]\nExecStart=/usr/bin/tam-ring-polkit\n")
        T.eq(#probe("verify", root, "local").problems, 0)
        T.contains(probe("verify", root, "foreign").problems[1],
            "runs a missing program: /usr/bin/tam-ring-polkit")
    end)
end)

S.test("verify skips missing rootstock programs guarded by ConditionPathExists", function()
    T.with_tempdir(function(root)
        file(root .. "/" .. UNITS .. "tam-bt-agent.service",
            "[Unit]\nConditionPathExists=/usr/bin/bt-agent\n\n[Service]\nExecStart=/usr/bin/bt-agent -c NoInputNoOutput\n")
        T.eq(#probe("verify", root, "foreign").problems, 0)
    end)
end)

S.test("verify still checks guarded rootstock programs when present but not executable", function()
    T.with_tempdir(function(root)
        file(root .. "/" .. UNITS .. "tam-bt-agent.service",
            "[Unit]\nConditionPathExists=/" .. UNITS .. "bt-agent\n\n[Service]\nExecStart=/" .. UNITS .. "bt-agent\n")
        file(root .. "/" .. UNITS .. "bt-agent", "#!/bin/sh\n", "644")
        T.contains(probe("verify", root, "foreign").problems[1],
            "tam-bt-agent.service runs a missing program: /" .. UNITS .. "bt-agent")
    end)
end)

S.test("verify does not exempt negated ConditionPathExists or missing cultivar programs", function()
    T.with_tempdir(function(root)
        file(root .. "/" .. UNITS .. "tam-neg.service",
            "[Unit]\nConditionPathExists=!/usr/bin/fcitx5\n\n[Service]\nExecStart=/usr/bin/fcitx5\n")
        file(root .. "/" .. UNITS .. "tam-cultivar.service",
            "[Unit]\nConditionPathExists=/" .. PAYLOAD .. "/bin/tam-ring-polkit\n\n[Service]\nExecStart=/" .. PAYLOAD .. "/bin/tam-ring-polkit\n")
        local problems = probe("verify", root, "foreign").problems
        T.eq(#problems, 2)
        T.contains(problems[1], "tam-cultivar.service runs a missing program:")
        T.contains(problems[2], "tam-neg.service runs a missing program: /usr/bin/fcitx5")
    end)
end)

return S
