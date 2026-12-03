local T = require("tam_test")
local P = require("tam_test.process")
package.path = "tools/lib/?.lua;" .. package.path
local json = require("json")
local S = T.suite("Grow transaction")

local function run(argv)
    local r = P.run(argv)
    T.eq(r.code, 0, r.stderr)
    return r.stdout
end

local function fixture(fn)
    T.with_tempdir(function(dir)
        local root = dir .. "/root"
        run({ "mkdir", root })
        local f = { root = root }
        function f.probe(op, spec)
            spec = spec or {}
            spec.op = op
            local r = P.run({ "python3", "-B", "tests/grow/transaction_probe.py", root },
                { stdin = json.encode(spec), env = { PYTHONPATH = "grow" } })
            T.eq(r.code, 0, r.stderr)
            return json.decode(r.stdout)
        end
        local constants = f.probe("constants")
        f.payload, f.links, f.shell = constants.payload, constants.links, constants.shell
        f.paths = f.probe("paths")
        function f.write(path, text, mode)
            run({ "mkdir", "-p", path:match("^(.*)/[^/]+$") })
            P.write(path, text)
            run({ "chmod", mode or "755", path })
        end
        function f.retain(version, files, umask)
            local stage = dir .. "/" .. version
            for path, text in pairs(files) do f.write(stage .. "/payload/" .. path, text) end
            local result = f.probe("retain", { version = version, stage = stage, umask = umask })
            return assert(result.digest, result.error)
        end
        function f.start(old, new, umask)
            local result = f.probe("start", { old = old, new = new, umask = umask })
            T.eq(result.error, nil)
        end
        function f.install_pair()
            local first = f.retain("first", {
                [f.payload .. "/bin/tam"] = "first",
                ["etc/profile.d/tamlinux.sh"] = "profile-1",
                ["usr/lib/issue.d/70-tamlinux.issue"] = "issue-1",
            })
            f.start(nil, first)
            local second = f.retain("second", {
                [f.payload .. "/bin/tam"] = "second",
                ["etc/profile.d/tamlinux.sh"] = "profile-2",
            })
            return first, second
        end
        fn(f)
    end)
end

local function exists(path)
    return P.run({ "test", "-e", path }).code == 0
end

S.test("upgrade, idempotence, rollback and symlinks", function()
    fixture(function(f)
        local local_bins = { f.root .. "/usr/local/bin/tam", f.root .. "/home/alice/.local/bin/tam" }
        for _, path in ipairs(local_bins) do f.write(path, "local version", "700") end
        local first, second = f.install_pair()
        f.start(first, second)
        local issue = f.root .. "/usr/lib/issue.d/70-tamlinux.issue"
        T.eq(exists(issue), false)
        T.eq(P.read(f.root .. "/" .. f.payload .. "/bin/tam"), "second")
        for _, link in ipairs(f.links) do
            T.eq(run({ "readlink", f.root .. "/" .. link[1] }), link[2] .. "\n")
        end
        f.start(second, second)
        T.eq(f.probe("current").previous, first)
        f.start(second, first)
        T.eq(P.read(f.root .. "/" .. f.payload .. "/bin/tam"), "first")
        T.eq(P.read(f.root .. "/etc/profile.d/tamlinux.sh"), "profile-1")
        T.eq(P.read(issue), "issue-1")
        for _, path in ipairs(local_bins) do T.eq(P.read(path), "local version") end
    end)
end)

S.test("instant symlink rollback and pruning", function()
    fixture(function(f)
        local previous, pruned, entry = nil, nil, f.payload .. "/share/tamlinux/version"
        local digests = {}
        for i = 1, 3 do
            local digest = f.retain("v" .. i, { [entry] = "0.6." .. 35 + i, ["etc/profile.d/tamlinux.sh"] = "same" })
            f.start(previous, digest)
            digests[i], previous = digest, digest
        end
        pruned = f.paths.versions .. "/" .. digests[1]
        T.eq(exists(pruned), false)
        for i = 2, 3 do run({ "test", "-d", f.paths.versions .. "/" .. digests[i] }) end
        T.eq(f.probe("start", { old = digests[3], new = digests[2], copy_failure = "unexpected copy on rollback" }).error, nil)
        T.eq(P.read(f.root .. "/" .. entry), "0.6.37")
        T.eq(run({ "readlink", f.paths.runtime }), "versions/" .. digests[2] .. "\n")
    end)
end)

S.test("destination redirects are refused", function()
    fixture(function(f)
        run({ "mkdir", "-p", f.root .. "/usr/local/etc" })
        run({ "ln", "-s", f.root .. "/usr/local/etc", f.root .. "/etc" })
        local first = f.retain("first", { ["etc/profile.d/tamlinux.sh"] = "first" })
        local result = f.probe("start", { new = first })
        T.eq(result.type, "ValueError")
        T.contains(result.error, "unsafe system directory")
        T.eq(exists(f.paths.pending), false)
    end)
end)

S.test("modified integration files are refused", function()
    fixture(function(f)
        local first, second = f.install_pair()
        P.write(f.root .. "/etc/profile.d/tamlinux.sh", "admin edit")
        local result = f.probe("start", { old = first, new = second })
        T.eq(result.type, "ValueError")
        T.contains(result.error, "unmanaged or modified destination")
    end)
end)

S.test("resume and rollback after interruption", function()
    fixture(function(f)
        local first, second = f.install_pair()
        local interrupted = f.probe("start", { old = first, new = second, copy_failure = "interrupted" })
        T.eq(interrupted.type, "OSError")
        T.contains(interrupted.error, "interrupted")
        T.ok(exists(f.paths.pending))
        T.eq(f.probe("complete").error, nil)
        T.eq(f.probe("current").current, second)
        T.eq(f.probe("start", { old = second, new = first, copy_failure = "interrupted" }).type, "OSError")
        T.eq(f.probe("complete", { reverse = true }).error, nil)
        T.eq(f.probe("current").current, second)
    end)
end)

S.test("uninstall restores a bare rootstock", function()
    fixture(function(f)
        f.write(f.root .. "/usr/bin/tam", "bud-elf", "644")
        f.write(f.root .. "/usr/share/doc/tamlinux/index.html", "bud-doc", "644")
        local first = f.retain("first", {
            [f.payload .. "/bin/tam"] = "scion-tam",
            [f.payload .. "/share/doc/index.html"] = "scion-doc",
            ["etc/profile.d/tamlinux.sh"] = "profile",
        })
        f.start(nil, first)
        run({ "test", "-L", f.root .. "/usr/bin/tam" })
        run({ "test", "-L", f.root .. "/usr/share/doc/tamlinux" })
        T.eq(f.probe("uninstall").error, nil)
        for _, path in ipairs({ "/usr/bin/tam", "/usr/bin/tamlinux", "/usr/share/doc/tamlinux",
            "/etc/profile.d/tamlinux.sh" }) do T.eq(exists(f.root .. path), false) end
        T.eq(exists(f.paths.active), false)
        T.eq(run({ "find", f.paths.versions, "-mindepth", "1", "-print" }), "")
    end)
end)

S.test("second lock holder is refused", function()
    fixture(function(f) T.eq(f.probe("lock").type, "BlockingIOError") end)
end)

S.test("restrictive umask keeps installation directories readable", function()
    fixture(function(f)
        local first = f.retain("first", {
            ["etc/profile.d/tamlinux.sh"] = "p",
            [f.payload .. "/share/tamlinux/version"] = "0.6.36",
        }, 63)
        f.start(nil, first, 63)
        for _, path in ipairs({ f.root .. "/usr", f.paths.versions, f.paths.versions .. "/" .. first,
            f.paths.versions .. "/" .. first .. "/share/tamlinux", f.root .. "/var/lib/tamlinux",
            f.root .. "/var/lib/tamlinux/manifests" }) do
            T.eq(run({ "stat", "-c", "%a", path }), "755\n", path)
        end
    end)
end)

S.test("shell registration and uninstall", function()
    fixture(function(f)
        local shells = f.root .. "/etc/shells"
        f.write(shells, "/bin/sh\n/usr/bin/bash\n", "644")
        local first, second = f.install_pair()
        local registered = "/bin/sh\n/usr/bin/bash\n" .. f.shell .. "\n"
        T.eq(P.read(shells), registered)
        f.start(first, second)
        T.eq(P.read(shells), registered)
        T.eq(f.probe("uninstall").error, nil)
        T.eq(P.read(shells), "/bin/sh\n/usr/bin/bash\n")
        T.eq(run({ "stat", "-c", "%a", shells }), "644\n")
    end)
end)

return S
