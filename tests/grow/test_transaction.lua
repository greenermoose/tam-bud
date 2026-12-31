local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local ffi = require("ffi")
local bit = require("bit")
local fs = require("tam.posix")
local json = require("tam.json")
local sha256 = require("tam.sha256")
local files = require("tam_grow.files")
local manifest = require("tam_grow.manifest")
local transaction = require("tam_grow.transaction")
local S = T.suite("Grow transaction")

local function run(argv)
    local r = P.run(argv)
    T.eq(r.code, 0, r.stderr)
    return r.stdout
end

local function lua_probe(root, spec)
    local op = spec.op
    if op == "constants" then
        return { payload = manifest.payload_current, links = transaction.cultivar_links,
            shell = "/usr/bin/tamlinux/tam-clam" }
    end
    local system = transaction.new(root)
    if op == "paths" then
        return { pending = system.pending, runtime = system.runtime, active = system.active,
            versions = system.versions }
    end
    local previous_umask = ffi.C.umask(spec.umask or tonumber("022", 8))
    local original_copy = files.copy
    if spec.copy_failure then files.copy = function() error(spec.copy_failure, 0) end end
    local ok, result = pcall(function()
        return system:locked(function()
            if op == "retain" then
                local path = spec.stage .. "/manifest.json"
                local contents = { version = spec.version:match("^%d") and spec.version or "0.8.0", rootstock = spec.rootstock, files = manifest.inventory(spec.stage .. "/payload") }
                files.write_json(path, contents)
                local digest = assert(sha256.file(path))
                system:retain(spec.stage, digest)
                return { digest = digest }
            elseif op == "start" then
                system:start(spec.old, spec.new)
            elseif op == "complete" then
                system:complete(spec.reverse)
            elseif op == "current" then
                return system:current()
            elseif op == "uninstall" then
                system:uninstall()
            elseif op == "lock" then
                return system:locked(function() return { entered = true } end)
            end
            return {}
        end)
    end)
    ffi.C.umask(previous_umask)
    files.copy = original_copy
    if ok then return result end
    return { error = tostring(result) }
end

local function fixture(fn)
    T.with_tempdir(function(dir)
        local root = dir .. "/root"
        run({ "mkdir", root })
        local f = { root = root }
        function f.probe(op, spec)
            spec = spec or {}
            spec.op = op
            return lua_probe(root, spec)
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
            local result = f.probe("retain", { version = version, stage = stage, umask = umask, rootstock = f.rootstock })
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

S.test("protect the floor across upgrades and explicit rollback", function()
    fixture(function(f)
        local entry = f.payload .. "/bin/tam"
        local function stage(v)
            return f.retain(v, { [entry] = v, ["etc/profile.d/tamlinux.sh"] = v })
        end
        local anchor = stage("0.7.27")
        f.start(nil, anchor)
        -- Migrate the two-field state written before anchor pinning.
        files.write_json(f.paths.active, { current = anchor, previous = json.null })
        local old = anchor
        for i = 0, 2 do
            local new = stage("0.8." .. i)
            f.start(old, new)
            old = new
        end
        T.eq(f.probe("current").anchor, anchor)
        f.start(old, anchor)
        T.eq(P.read(f.root .. "/" .. entry), "0.7.27")
        T.eq(P.read(f.root .. "/etc/profile.d/tamlinux.sh"), "0.7.27")
        T.eq(pcall(stage, "0.7.26"), false)
        local receipt = { version = "0.7.26", files = {} }
        local old_path = f.root .. "/var/lib/tamlinux/manifests/obsolete"
        files.write_json(old_path, receipt)
        local obsolete = assert(sha256.file(old_path))
        assert(os.rename(old_path, old_path:gsub("obsolete$", obsolete .. ".json")))
        T.contains(f.probe("start", { old = anchor, new = obsolete }).error, "0.7.27 or newer")
        T.eq(exists(f.paths.pending), false)
        P.write(f.paths.versions .. "/" .. anchor .. "/bin/tam", "damaged")
        T.contains(f.probe("start", { old = anchor, new = old }).error, "differs")
    end)
end)

S.test("destination redirects are refused", function()
    fixture(function(f)
        run({ "mkdir", "-p", f.root .. "/usr/local/etc" })
        run({ "ln", "-s", f.root .. "/usr/local/etc", f.root .. "/etc" })
        local first = f.retain("first", { ["etc/profile.d/tamlinux.sh"] = "first" })
        local result = f.probe("start", { new = first })
        T.contains(result.error, "unsafe system directory")
        T.eq(exists(f.paths.pending), false)
    end)
end)

S.test("modified integration files are refused", function()
    fixture(function(f)
        local first, second = f.install_pair()
        P.write(f.root .. "/etc/profile.d/tamlinux.sh", "admin edit")
        local result = f.probe("start", { old = first, new = second })
        T.contains(result.error, "unmanaged or modified destination")
    end)
end)

S.test("resume and rollback after interruption", function()
    fixture(function(f)
        local first, second = f.install_pair()
        local interrupted = f.probe("start", { old = first, new = second, copy_failure = "interrupted" })
        T.contains(interrupted.error, "interrupted")
        T.ok(exists(f.paths.pending))
        T.eq(f.probe("complete").error, nil)
        T.eq(f.probe("current").current, second)
        T.contains(f.probe("start", { old = second, new = first, copy_failure = "interrupted" }).error, "interrupted")
        T.eq(f.probe("complete", { reverse = true }).error, nil)
        T.eq(f.probe("current").current, second)
    end)
end)

S.test("the rollback command undoes an interrupted installation", function()
    fixture(function(f)
        local function rollback()
            local r = P.run({ (arg and arg[-1]) or "lua5.5", "-E", "grow/main.lua", "rollback", "--root", f.root })
            T.eq(r.code, 0, r.stdout .. r.stderr)
            T.ok(not exists(f.paths.pending))
        end
        local first, second = f.install_pair()
        T.contains(f.probe("start", { old = first, new = second, copy_failure = "interrupted" }).error, "interrupted")
        rollback()
        T.eq(f.probe("current").current, first)
        -- The completed rollback left second as the previous version.
        T.contains(f.probe("start", { old = first, new = second, copy_failure = "interrupted" }).error, "interrupted")
        rollback()
        T.eq(f.probe("current").current, first)
    end)
    fixture(function(f)
        local first = f.retain("first", { [f.payload .. "/bin/tam"] = "first", ["etc/profile.d/tamlinux.sh"] = "profile-1" })
        T.contains(f.probe("start", { new = first, copy_failure = "interrupted" }).error, "interrupted")
        local r = P.run({ (arg and arg[-1]) or "lua5.5", "-E", "grow/main.lua", "rollback", "--root", f.root })
        T.eq(r.code, 0, r.stdout .. r.stderr)
        T.eq(f.probe("current").current, nil)
        T.ok(not exists(f.paths.pending))
    end)
end)

S.test("live recovery without --apply only says what it would do", function()
    local main = require("tam_grow.main")
    local digest = ("ab"):rep(32)
    for action, says in pairs({ rollback = "switch this computer to installation abababababab.",
        resume = "finish the interrupted change", uninstall = "remove Tamlinux from this computer" }) do
        local notice = main.live_recovery_notice(action, digest)
        T.contains(notice, "Nothing was changed.")
        T.contains(notice, says)
        T.contains(notice, "tam grow " .. action)
        T.contains(notice, " --apply")
    end
    -- pkexec cannot give root here, so a regression cannot remove anything.
    for _, action in ipairs({ "resume", "uninstall" }) do
        local r = P.run({ "setpriv", "--no-new-privs", (arg and arg[-1]) or "lua5.5", "-E", "grow/main.lua", action })
        T.eq(r.code, 1, action)
        T.contains(r.stderr, "Nothing was changed.", action)
    end
end)

S.test("uninstall restores a bare rootstock", function()
    fixture(function(f)
        f.write(f.root .. "/usr/bin/tam", "bud-elf", "644")
        f.write(f.root .. "/usr/bin/tam-go", "bud-go", "644")
        f.write(f.root .. "/usr/bin/tam-grow", "bud-grow", "644")
        f.write(f.root .. "/usr/bin/tam-wipe", "bud-wipe", "644")
        f.write(f.root .. "/usr/share/doc/tamlinux/index.html", "bud-doc", "644")
        local first = f.retain("first", {
            [f.payload .. "/bin/tam"] = "scion-tam",
            [f.payload .. "/bin/tam-go"] = "scion-go",
            [f.payload .. "/bin/tam-grow"] = "scion-grow",
            [f.payload .. "/bin/tam-wipe"] = "scion-wipe",
            [f.payload .. "/share/doc/index.html"] = "scion-doc",
            ["etc/profile.d/tamlinux.sh"] = "profile",
        })
        f.start(nil, first)
        run({ "test", "-L", f.root .. "/usr/bin/tam" })
        run({ "test", "-L", f.root .. "/usr/bin/tam-go" })
        run({ "test", "-L", f.root .. "/usr/bin/tam-grow" })
        run({ "test", "-L", f.root .. "/usr/bin/tam-wipe" })
        run({ "test", "-L", f.root .. "/usr/share/doc/tamlinux" })
        T.eq(f.probe("uninstall").error, nil)
        for _, path in ipairs({ "/usr/bin/tam", "/usr/bin/tam-go", "/usr/bin/tam-grow", "/usr/bin/tam-wipe",
            "/usr/bin/tamlinux", "/usr/share/doc/tamlinux",
            "/etc/profile.d/tamlinux.sh" }) do T.eq(exists(f.root .. path), false) end
        T.eq(exists(f.paths.active), false)
        T.eq(run({ "find", f.paths.versions, "-mindepth", "1", "-print" }), "")
    end)
end)

S.test("second lock holder is refused", function()
    fixture(function(f) T.contains(f.probe("lock").error, "Resource temporarily unavailable") end)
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

S.test("Lua Grow binds live activation and recovers through the isolated loader", function()
    T.with_tempdir(function(dir)
        local main = require("tam_grow.main")
        local script = dir .. "/grow/main.lua"
        T.eq(main.privileged_command(script, { "transaction", "rollback", "--root", "/", "--live-recovery" }),
            { "/usr/bin/pkexec", "/usr/bin/lua5.5", "-E", script, "transaction", "rollback", "--root", "/", "--live-recovery" })

        local stage = dir .. "/stage"
        run({ "mkdir", "-p", stage .. "/payload/usr/bin" })
        P.write(stage .. "/payload/usr/bin/hello", "hi\n")
        local digest = ("a"):rep(64)
        local parent = dir .. "/op-parent"
        run({ "mkdir", "-p", parent .. "/tam-grow-Killed/payload" })
        -- Another installation that is still running holds this lock.
        run({ "mkdir", parent .. "/tam-grow-Active" })
        local active = ffi.C.open(parent .. "/tam-grow-Active", bit.bor(fs.O_RDONLY, fs.O_DIRECTORY))
        T.ok(active >= 0)
        T.eq(ffi.C.flock(active, bit.bor(fs.LOCK_EX, fs.LOCK_NB)), 0)
        local run_transaction, install_plan = transaction.run, transaction.install_plan
        local previewed, installed = false, false
        transaction.run = function(action, options)
            T.eq(action, "preview")
            T.eq(options, { stage = stage, digest = digest, root = "/" })
            previewed = true
            return { manifest = digest, version = "0.7.21", root = "/" }
        end
        transaction.install_plan = function(path)
            T.eq(fs.lstat(path).perm, tonumber("600", 8))
            local operation = fs.dirname(path)
            T.eq(fs.lstat(operation).perm, tonumber("700", 8))
            local plan = json.decode(P.read(path))
            T.eq(plan.host, transaction.host())
            T.eq(plan.target.manifest, digest)
            T.eq(P.read(operation .. "/" .. digest .. "/payload/usr/bin/hello"), "hi\n")
            installed = true
        end
        local ok, detail = pcall(main.install_live_stage, stage, digest, parent)
        transaction.run, transaction.install_plan = run_transaction, install_plan
        T.ok(ok, tostring(detail))
        T.eq(previewed and installed, true)
        T.eq(run({ "find", parent, "-mindepth", "1", "-print" }), parent .. "/tam-grow-Active\n")
        ffi.C.close(active)
    end)
end)

S.test("the Alpine login prompt shows the welcome and gets its own text back", function()
    local original = "Welcome to Alpine Linux 3.25\nKernel \\r on \\m (\\l)\n\n"
    local relative = "usr/lib/issue.d/70-tamlinux.issue"
    local function banner(version)
        return "\n  /\\\\  Welcome to Tamlinux " .. version .. "!\n  Rootstock: \\S{PRETTY_NAME}\n"
            .. "  Build:     \\S{BUILD_ID}\n  Kernel:    \\r\n"
    end
    local function shown(version)
        return "\n  /\\\\  Welcome to Tamlinux " .. version .. "!\n  Rootstock: Alpine Linux\n  Kernel:    \\r\n"
    end
    local function alpine(text, fn, id)
        fixture(function(f)
            local issue, record = f.root .. "/etc/issue", f.root .. "/var/lib/tamlinux/issue.json"
            if id ~= "arch" then
                f.rootstock = "alpine-openrc"
                f.write(f.root .. "/lib/apk/db/installed", "P:busybox\n", "644")
            end
            f.write(f.root .. "/usr/lib/os-release", "ID=" .. (id or "alpine") .. "\n", "644")
            f.write(issue, text, "644")
            local function pair()
                local first = f.retain("first", { [f.payload .. "/bin/tam"] = "1", [relative] = banner("0.8.8") })
                f.start(nil, first)
                return first, f.retain("second", { [f.payload .. "/bin/tam"] = "2", [relative] = banner("0.8.9") })
            end
            fn(f, issue, record, pair)
        end)
    end
    alpine(original, function(f, issue, record, pair)
        local first, second = pair()
        T.eq(P.read(issue), shown("0.8.8"))
        f.start(first, second)
        T.eq(P.read(issue), shown("0.8.9"))
        f.start(second, first)
        T.eq(P.read(issue), shown("0.8.8"))
        T.eq(run({ "stat", "-c", "%a", issue }), "644\n")
        -- A switch interrupted between the record and the file can finish.
        files.write_json(record, { original = original, before = shown("0.8.8"), welcome = shown("0.8.9") })
        f.start(first, second)
        T.eq(P.read(issue), shown("0.8.9"))
        T.eq(f.probe("uninstall").error, nil)
        T.eq(P.read(issue), original)
        T.eq(exists(record), false)
    end)
    alpine(original, function(f, issue, record, pair)
        local first, second = pair()
        P.write(issue, "Fred's laptop\n")
        f.start(first, second)
        T.eq(P.read(issue), "Fred's laptop\n")
        T.eq(f.probe("uninstall").error, nil)
        T.eq(P.read(issue), "Fred's laptop\n")
        T.eq(exists(record), false)
    end)
    alpine("My own text\n", function(_, issue, record, pair)
        pair()
        T.eq(P.read(issue), "My own text\n")
        T.eq(exists(record), false)
    end)
    alpine(original, function(_, issue, _, pair)
        pair()
        T.eq(P.read(issue), original)
    end, "arch")
    alpine(original, function(_, issue, record, pair)
        run({ "mv", issue, issue .. ".real" })
        run({ "ln", "-s", "issue.real", issue })
        pair()
        T.eq(P.read(issue .. ".real"), original)
        T.eq(exists(record), false)
    end)
end)

S.test("the Alpine message of the day gives way to the greeting and comes back", function()
    local original = [[
Welcome to Alpine!

The Alpine Wiki contains a large amount of how-to guides and general
information about administrating Alpine systems.
See <https://wiki.alpinelinux.org/>.

You can setup the system with the command: setup-alpine

You may change this message by editing /etc/motd.

]]
    local greeting = require("tam_grow.layout").profile_script
    local function alpine(text, fn)
        fixture(function(f)
            f.rootstock = "alpine-openrc"
            f.write(f.root .. "/lib/apk/db/installed", "P:busybox\n", "644")
            f.write(f.root .. "/usr/lib/os-release", "ID=alpine\n", "644")
            local motd = f.root .. "/etc/motd"
            f.write(motd, text, "644")
            fn(f, motd, function(name, profile)
                return f.retain(name, { ["etc/profile.d/tamlinux.sh"] = profile })
            end)
        end)
    end
    alpine(original, function(f, motd, retain)
        local old = retain("old", "# no greeting\n")
        f.start(nil, old)
        T.eq(P.read(motd), original)
        local new = retain("new", greeting)
        f.start(old, new)
        T.eq(P.read(motd), "")
        f.start(new, old)
        T.eq(P.read(motd), original)
        f.start(old, new)
        T.eq(f.probe("uninstall").error, nil)
        T.eq(P.read(motd), original)
        T.eq(exists(f.root .. "/var/lib/tamlinux/motd.json"), false)
    end)
    alpine(original .. "Lab machine 4\n", function(f, motd, retain)
        f.start(nil, retain("new", greeting))
        T.eq(P.read(motd), original .. "Lab machine 4\n")
    end)
end)

S.test("a cultivar installs only on the rootstock it was built for", function()
    T.with_tempdir(function(dir)
        local root = dir .. "/root"
        run({ "mkdir", "-p", root .. "/usr/lib", root .. "/lib/apk/db", root .. "/var/db/xbps", root .. "/var/db/pkg" })
        P.write(root .. "/lib/apk/db/installed", "P:busybox\n")
        P.write(root .. "/var/db/xbps/pkgdb-0.38.plist",
            '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict></dict></plist>\n')
        local function stage(name, rootstock)
            local path = dir .. "/" .. name
            run({ "mkdir", "-p", path .. "/payload/" .. manifest.payload_current .. "/bin" })
            P.write(path .. "/payload/" .. manifest.payload_current .. "/bin/tam", name)
            files.write_json(path .. "/manifest.json", { version = "0.8.0", rootstock = rootstock,
                files = manifest.inventory(path .. "/payload") })
            return { root = root, stage = path, digest = assert(sha256.file(path .. "/manifest.json")), verbosity = 0 }
        end
        local arch = stage("arch")
        local alpine = stage("alpine", "alpine-openrc")
        local void = stage("void", "void-runit")
        local gentoo = stage("gentoo", "gentoo-openrc")
        local function refused(options, expected)
            local ok, detail = pcall(transaction.run, "install", options)
            T.eq(ok, false)
            T.contains(tostring(detail), expected)
            T.eq(transaction.run("status", { root = root }).current, json.null)
        end
        refused(alpine, "built for alpine-openrc, but the target is arch-systemd")
        refused(void, "built for void-runit, but the target is arch-systemd")
        refused(gentoo, "built for gentoo-openrc, but the target is arch-systemd")
        P.write(root .. "/usr/lib/os-release", "ID=alpine\n")
        refused(arch, "built for arch-systemd, but the target is alpine-openrc")
        refused(void, "built for void-runit, but the target is alpine-openrc")
        refused(gentoo, "built for gentoo-openrc, but the target is alpine-openrc")
        transaction.run("install", alpine)
        T.eq(transaction.run("status", { root = root }).current, alpine.digest)
        transaction.run("rollback", { root = root, verbosity = 0 })
        T.eq(transaction.run("status", { root = root }).current, json.null)
        T.eq(fs.lexists(root .. "/usr/bin/tamlinux"), false)
        T.eq(require("tam_grow.main").privileged_command("/x", {}, root), { "/usr/bin/pkexec", "/usr/bin/lua5.5", "-E", "/x" })

        P.write(root .. "/usr/lib/os-release", 'ID="void"\n')
        refused(arch, "built for arch-systemd, but the target is void-runit")
        refused(alpine, "built for alpine-openrc, but the target is void-runit")
        refused(gentoo, "built for gentoo-openrc, but the target is void-runit")
        transaction.run("install", void)
        T.eq(transaction.run("status", { root = root }).current, void.digest)
        transaction.run("rollback", { root = root, verbosity = 0 })
        T.eq(transaction.run("status", { root = root }).current, json.null)
        T.eq(fs.lexists(root .. "/usr/bin/tamlinux"), false)
        T.eq(require("tam_grow.main").privileged_command("/x", {}, root), { "/usr/bin/pkexec", "/usr/bin/lua5.5", "-E", "/x" })

        P.write(root .. "/usr/lib/os-release", "ID='gentoo'\n")
        refused(arch, "built for arch-systemd, but the target is gentoo-openrc")
        refused(alpine, "built for alpine-openrc, but the target is gentoo-openrc")
        refused(void, "built for void-runit, but the target is gentoo-openrc")
        transaction.run("install", gentoo)
        T.eq(transaction.run("status", { root = root }).current, gentoo.digest)
        transaction.run("rollback", { root = root, verbosity = 0 })
        T.eq(transaction.run("status", { root = root }).current, json.null)
        T.eq(fs.lexists(root .. "/usr/bin/tamlinux"), false)
        T.eq(require("tam_grow.main").privileged_command("/x", {}, root), { "/usr/bin/pkexec", "/usr/bin/lua5.5", "-E", "/x" })
    end)
end)

S.test("Void replaces only stock /etc/issue, ignores /etc/motd, and blocks external XBPS collisions", function()
    local original = "Void \\r (\\n) (\\l)\n"
    local relative = "usr/lib/issue.d/70-tamlinux.issue"
    local function banner(version)
        return "\nWelcome to Tamlinux " .. version .. "!\nRootstock: \\S{PRETTY_NAME}\nKernel: \\r\n"
    end
    local function empty_pkgdb()
        return '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict></dict></plist>\n'
    end
    local function setup_void(issue_text, motd_text, fn)
        fixture(function(f)
            f.rootstock = "void-runit"
            f.write(f.root .. "/usr/lib/os-release", 'ID="void"\nPRETTY_NAME="Void Linux"\n', "644")
            f.write(f.root .. "/var/db/xbps/pkgdb-0.38.plist", empty_pkgdb(), "644")
            local issue = f.root .. "/etc/issue"
            local motd = f.root .. "/etc/motd"
            local record = f.root .. "/var/lib/tamlinux/issue.json"
            f.write(issue, issue_text, "644")
            if motd_text ~= nil then f.write(motd, motd_text, "644") end
            local function pair()
                local first = f.retain("first", {
                    [f.payload .. "/bin/tam"] = "1",
                    [relative] = banner("0.8.9"),
                    ["etc/profile.d/tamlinux.sh"] = "# profile 1\n",
                })
                f.start(nil, first)
                return first, f.retain("second", {
                    [f.payload .. "/bin/tam"] = "2",
                    [relative] = banner("0.8.10"),
                    ["etc/profile.d/tamlinux.sh"] = "# profile 2\n",
                })
            end
            fn(f, issue, motd, record, pair)
        end)
    end

    -- Lifecycle: install, update, interrupted resume, rollback, uninstall.
    setup_void(original, nil, function(f, issue, motd, record, pair)
        local first, second = pair()
        T.eq(P.read(issue), banner("0.8.9"))
        T.eq(exists(motd), false)
        f.start(first, second)
        T.eq(P.read(issue), banner("0.8.10"))
        f.start(second, first)
        T.eq(P.read(issue), banner("0.8.9"))
        -- Interrupted switch between writing issue.json and updating /etc/issue can finish cleanly.
        files.write_json(record, { original = original, before = banner("0.8.9"), welcome = banner("0.8.10") })
        f.start(first, second)
        T.eq(P.read(issue), banner("0.8.10"))
        f.start(second, first)
        T.eq(P.read(issue), banner("0.8.9"))

        -- Direct XBPS change outside Grow taking ownership of profile.d blocks switches.
        f.write(f.root .. "/var/db/xbps/pkgdb-0.38.plist", [[<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>ext-pkg</key><dict>
  <key>pkgname</key><string>ext-pkg</string>
  <key>state</key><string>installed</string>
  <key>installed_size</key><integer>42</integer>
</dict></dict></plist>
]], "644")
        f.write(f.root .. "/var/db/xbps/.ext-pkg-files.plist", [[<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>files</key><array>
  <dict><key>file</key><string>/etc/profile.d/tamlinux.sh</string></dict>
</array></dict></plist>
]], "644")
        local ok_upd, err_upd = pcall(f.start, first, second)
        T.eq(ok_upd, false)
        T.contains(tostring(err_upd), "owned by xbps package ext-pkg")
        T.eq(P.read(f.root .. "/etc/profile.d/tamlinux.sh"), "# profile 1\n")

        T.contains(tostring(f.probe("uninstall").error), "owned by xbps package ext-pkg")

        -- Non-colliding external XBPS package leaves Grow free to uninstall cleanly.
        f.write(f.root .. "/var/db/xbps/.ext-pkg-files.plist", [[<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>files</key><array>
  <dict><key>file</key><string>/usr/bin/ext-tool</string></dict>
</array></dict></plist>
]], "644")
        T.eq(f.probe("uninstall").error, nil)
        T.eq(P.read(issue), original)
        T.eq(exists(record), false)
        T.eq(exists(motd), false)
    end)

    -- Custom /etc/issue and custom /etc/motd stay untouched.
    setup_void("Custom Void banner\n", "Custom Void MOTD\n", function(f, issue, motd, record, pair)
        pair()
        T.eq(P.read(issue), "Custom Void banner\n")
        T.eq(P.read(motd), "Custom Void MOTD\n")
        T.eq(exists(record), false)
        T.eq(f.probe("uninstall").error, nil)
        T.eq(P.read(issue), "Custom Void banner\n")
        T.eq(P.read(motd), "Custom Void MOTD\n")
    end)
end)

S.test("Void login prompt omits a field its os-release lacks, such as BUILD_ID", function()
    local original = "Void \\r (\\n) (\\l)\n"
    local relative = "usr/lib/issue.d/70-tamlinux.issue"
    local welcome = "\nWelcome to Tamlinux 0.8.9!\n\n     Rootstock: \\S{PRETTY_NAME}\n"
        .. "     Build:     \\S{BUILD_ID}\n     Kernel:    \\r\n\n     Log in.\n\n"
    local without = "\nWelcome to Tamlinux 0.8.9!\n\n     Rootstock: \\S{PRETTY_NAME}\n"
        .. "     Kernel:    \\r\n\n     Log in.\n\n"
    local function setup(files_by_path, fn)
        fixture(function(f)
            f.rootstock = "void-runit"
            for name, text in pairs(files_by_path) do f.write(f.root .. "/" .. name, text, "644") end
            f.write(f.root .. "/var/db/xbps/pkgdb-0.38.plist",
                '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict></dict></plist>\n', "644")
            f.write(f.root .. "/etc/issue", original, "644")
            f.start(nil, f.retain("first", { [f.payload .. "/bin/tam"] = "1", [relative] = welcome }))
            fn(f, f.root .. "/etc/issue")
        end)
    end
    local void = 'NAME="Void"\nID="void"\nPRETTY_NAME="Void Linux"\n'
    setup({ ["usr/lib/os-release"] = void }, function(f, issue)
        T.eq(P.read(issue), without)
        T.eq(P.read(issue):find("Build:", 1, true), nil)
        T.eq(f.probe("uninstall").error, nil)
        T.eq(P.read(issue), original)
    end)
    -- /etc/os-release wins over /usr/lib/os-release, as in agetty; an empty value counts as missing.
    setup({ ["usr/lib/os-release"] = void, ["etc/os-release"] = void .. 'BUILD_ID=""\n' }, function(_, issue)
        T.eq(P.read(issue), without)
    end)
    setup({ ["usr/lib/os-release"] = void, ["etc/os-release"] = void .. "BUILD_ID=20261220\n" }, function(_, issue)
        T.eq(P.read(issue), welcome)
    end)
end)

local function snapshot_paths(root, relatives)
    local out = {}
    local function visit(rel)
        local path = root .. "/" .. rel
        local info = fs.lstat(path)
        if not info then
            out[#out + 1] = rel .. "=MISSING"
        elseif info.is_link then
            out[#out + 1] = rel .. "=L:" .. assert(fs.readlink(path))
        elseif info.is_dir then
            out[#out + 1] = rel .. "=D:" .. string.format("%o", info.perm)
            local entries = assert(fs.listdir(path))
            table.sort(entries)
            for _, name in ipairs(entries) do visit(rel .. "/" .. name) end
        else
            out[#out + 1] = rel .. "=F:" .. string.format("%o", info.perm) .. ":" .. P.read(path)
        end
    end
    for _, rel in ipairs(relatives) do visit(rel) end
    table.sort(out)
    return table.concat(out, "\n")
end

local function make_gentoo_banner(version)
    return "\nWelcome to Tamlinux " .. version .. "!\n\n     Rootstock: \\S{PRETTY_NAME}\n"
        .. "     Build:     \\S{BUILD_ID}\n     Kernel:    \\r\n\n     Log in.\n\n"
end

local function make_gentoo_shown(version)
    return "\nWelcome to Tamlinux " .. version .. "!\n\n     Rootstock: \\S{PRETTY_NAME}\n"
        .. "     Kernel:    \\r\n\n     Log in.\n\n"
end

local gentoo_stock_issue = "\nThis is \\n (\\s \\m \\r) \\t\n\n"
local gentoo_os_release = "NAME='Gentoo'\nID='gentoo'\nPRETTY_NAME='Gentoo Linux'\nVERSION_ID='2.18'\n"
local gentoo_protected_paths = {
    "etc/portage",
    "etc/fstab",
    "etc/motd",
    "etc/runlevels",
    "etc/init.d/custom-svc",
    "usr/local/bin/local-tool",
    "home/alice",
}

local function setup_gentoo_fixture(issue_text, motd_text, fn)
    local md5 = ("0123456789abcdef"):rep(2)
    fixture(function(f)
        f.rootstock = "gentoo-openrc"
        f.write(f.root .. "/usr/lib/os-release", gentoo_os_release, "644")
        f.write(f.root .. "/var/db/pkg/sys-apps/openrc-0.64.4/CONTENTS",
            "obj /usr/bin/openrc " .. md5 .. " 1700000000\n", "644")
        f.write(f.root .. "/var/db/pkg/sys-apps/systemd-utils-260.1-r1/CONTENTS",
            "obj /usr/bin/udevadm " .. md5 .. " 1700000000\n", "644")
        f.write(f.root .. "/etc/issue", issue_text, "644")
        if motd_text ~= nil then f.write(f.root .. "/etc/motd", motd_text, "644") end
        f.write(f.root .. "/etc/shells", "/bin/sh\n/usr/bin/bash\n", "644")
        f.write(f.root .. "/etc/portage/make.conf", 'COMMON_FLAGS="-O2 -pipe"\n', "644")
        f.write(f.root .. "/etc/fstab", "/dev/sda2 / ext4 defaults 0 1\n", "644")
        f.write(f.root .. "/etc/init.d/custom-svc", "#!/sbin/openrc-run\n", "755")
        run({ "mkdir", "-p", f.root .. "/etc/runlevels/boot", f.root .. "/etc/runlevels/default" })
        run({ "ln", "-s", "/etc/init.d/net.lo", f.root .. "/etc/runlevels/boot/net.lo" })
        run({ "ln", "-s", "/etc/init.d/net.eth0", f.root .. "/etc/runlevels/boot/net.eth0" })
        run({ "ln", "-s", "/etc/init.d/dbus", f.root .. "/etc/runlevels/default/dbus" })
        run({ "ln", "-s", "/etc/init.d/dhcpcd", f.root .. "/etc/runlevels/default/dhcpcd" })
        run({ "ln", "-s", "/etc/init.d/elogind", f.root .. "/etc/runlevels/default/elogind" })
        f.write(f.root .. "/usr/local/bin/local-tool", "#!/bin/sh\necho local\n", "700")
        f.write(f.root .. "/home/alice/.local/bin/tam", "alice-local\n", "700")
        f.write(f.root .. "/home/alice/.config/custom/settings.conf", "theme=forest\n", "644")
        f.write(f.root .. "/home/alice/notes.txt", "keep me\n", "600")
        local issue_rel = "usr/lib/issue.d/70-tamlinux.issue"
        local function retain_v1()
            return f.retain("0.8.9", {
                [f.payload .. "/bin/tam"] = "tam-v1",
                [issue_rel] = make_gentoo_banner("0.8.9"),
                ["etc/profile.d/tamlinux.sh"] = "# profile v1\n",
            })
        end
        local function retain_v2()
            return f.retain("0.8.10", {
                [f.payload .. "/bin/tam"] = "tam-v2",
                [f.payload .. "/bin/tam-moon"] = "moon-v2",
                ["usr/lib/lua/5.5/ffi.so"] = "ffi-v2",
                ["usr/lib/lua/5.5/bit.so"] = "bit-v2",
                [issue_rel] = make_gentoo_banner("0.8.10"),
                ["etc/profile.d/tamlinux.sh"] = "# profile v2\n",
            })
        end
        fn(f, retain_v1, retain_v2, md5)
    end)
end

S.test("Gentoo replaces only stock /etc/issue, drops missing BUILD_ID, and restores on uninstall", function()
    local shells_original = "/bin/sh\n/usr/bin/bash\n"
    setup_gentoo_fixture(gentoo_stock_issue, nil, function(f, retain_v1, retain_v2)
        local issue = f.root .. "/etc/issue"
        local motd = f.root .. "/etc/motd"
        local shells = f.root .. "/etc/shells"
        local record = f.root .. "/var/lib/tamlinux/issue.json"
        local protected_before = snapshot_paths(f.root, gentoo_protected_paths)
        local v1 = retain_v1()

        f.start(nil, v1)
        local v2 = retain_v2()
        T.eq(P.read(issue), make_gentoo_shown("0.8.9"))
        T.eq(P.read(issue):find("Build:", 1, true), nil)
        T.eq(exists(motd), false)
        T.eq(P.read(shells), shells_original .. f.shell .. "\n")
        T.eq(run({ "stat", "-c", "%a", shells }), "644\n")
        T.eq(snapshot_paths(f.root, gentoo_protected_paths), protected_before)

        f.start(v1, v2)
        T.eq(P.read(issue), make_gentoo_shown("0.8.10"))
        T.eq(P.read(f.root .. "/" .. f.payload .. "/bin/tam-moon"), "moon-v2")
        T.eq(P.read(f.root .. "/usr/lib/lua/5.5/ffi.so"), "ffi-v2")
        T.eq(P.read(f.root .. "/usr/lib/lua/5.5/bit.so"), "bit-v2")
        T.eq(P.read(shells), shells_original .. f.shell .. "\n")

        -- Idempotent reinstall keeps previous generation.
        f.start(v2, v2)
        T.eq(f.probe("current").previous, v1)

        -- Rollback removes optional tam-moon / Lua 5.5 C modules and restores v1 banner.
        f.start(v2, v1)
        T.eq(P.read(issue), make_gentoo_shown("0.8.9"))
        T.eq(exists(f.root .. "/" .. f.payload .. "/bin/tam-moon"), false)
        T.eq(exists(f.root .. "/usr/lib/lua/5.5/ffi.so"), false)
        T.eq(exists(f.root .. "/usr/lib/lua/5.5/bit.so"), false)
        T.eq(snapshot_paths(f.root, gentoo_protected_paths), protected_before)

        -- Re-apply v2 then uninstall cleanly.
        f.start(v1, v2)
        T.eq(f.probe("uninstall").error, nil)
        T.eq(P.read(issue), gentoo_stock_issue)
        T.eq(run({ "stat", "-c", "%a", issue }), "644\n")
        T.eq(exists(record), false)
        T.eq(exists(motd), false)
        T.eq(P.read(shells), shells_original)
        T.eq(run({ "stat", "-c", "%a", shells }), "644\n")
        T.eq(exists(f.root .. "/usr/lib/lua/5.5/ffi.so"), false)
        T.eq(exists(f.root .. "/usr/lib/lua/5.5/bit.so"), false)
        T.eq(exists(f.paths.active), false)
        T.eq(run({ "find", f.paths.versions, "-mindepth", "1", "-print" }), "")
        T.eq(snapshot_paths(f.root, gentoo_protected_paths), protected_before)
    end)

    -- Custom /etc/issue, custom /etc/motd, and edited /etc/issue stay untouched.
    setup_gentoo_fixture("Custom Gentoo banner\n", "Custom Gentoo MOTD\n", function(f, retain_v1, retain_v2)
        local protected_before = snapshot_paths(f.root, gentoo_protected_paths)
        local v1 = retain_v1()
        f.start(nil, v1)
        local v2 = retain_v2()
        f.start(v1, v2)
        f.start(v2, v1)
        T.eq(P.read(f.root .. "/etc/issue"), "Custom Gentoo banner\n")
        T.eq(P.read(f.root .. "/etc/motd"), "Custom Gentoo MOTD\n")
        T.eq(exists(f.root .. "/var/lib/tamlinux/issue.json"), false)
        T.eq(f.probe("uninstall").error, nil)
        T.eq(P.read(f.root .. "/etc/issue"), "Custom Gentoo banner\n")
        T.eq(P.read(f.root .. "/etc/motd"), "Custom Gentoo MOTD\n")
        T.eq(snapshot_paths(f.root, gentoo_protected_paths), protected_before)
    end)

    setup_gentoo_fixture(gentoo_stock_issue, "Custom Gentoo MOTD\n", function(f, retain_v1, retain_v2)
        local v1 = retain_v1()
        local issue = f.root .. "/etc/issue"
        f.start(nil, v1)
        local v2 = retain_v2()
        P.write(issue, "Operator edit\n")
        f.start(v1, v2)
        T.eq(P.read(issue), "Operator edit\n")
        T.eq(f.probe("uninstall").error, nil)
        T.eq(P.read(issue), "Operator edit\n")
        T.eq(exists(f.root .. "/var/lib/tamlinux/issue.json"), false)
    end)

    -- Symlinked /etc/issue is never overwritten.
    setup_gentoo_fixture(gentoo_stock_issue, nil, function(f, retain_v1)
        local issue = f.root .. "/etc/issue"
        run({ "mv", issue, issue .. ".real" })
        run({ "ln", "-s", "issue.real", issue })
        local v1 = retain_v1()
        f.start(nil, v1)
        T.eq(P.read(issue .. ".real"), gentoo_stock_issue)
        T.eq(exists(f.root .. "/var/lib/tamlinux/issue.json"), false)
    end)
end)

S.test("Gentoo handles interrupted updates, resume, rollback, and direct Portage changes", function()
    local lua_bin = (arg and arg[-1]) or "lua5.5"
    local function cli(args)
        local argv = { lua_bin, "-E", "grow/main.lua" }
        for _, a in ipairs(args) do argv[#argv + 1] = a end
        return P.run(argv)
    end

    -- 1. Interrupted first install rolls back cleanly to bare rootstock.
    setup_gentoo_fixture(gentoo_stock_issue, "Keep MOTD\n", function(f, retain_v1)
        local protected_before = snapshot_paths(f.root, gentoo_protected_paths)
        local v1 = retain_v1()
        T.contains(f.probe("start", { new = v1, copy_failure = "interrupted" }).error, "interrupted")
        T.ok(exists(f.paths.pending))
        local r = cli({ "rollback", "--root", f.root })
        T.eq(r.code, 0, r.stdout .. r.stderr)
        T.eq(exists(f.paths.pending), false)
        T.eq(f.probe("current").current, nil)
        T.eq(P.read(f.root .. "/etc/issue"), gentoo_stock_issue)
        T.eq(exists(f.root .. "/usr/bin/tamlinux"), false)
        T.eq(snapshot_paths(f.root, gentoo_protected_paths), protected_before)
    end)

    -- 2. Interrupted update: uninstall blocked, resume finishes, rollback reverts, wrong digest refused,
    --    interrupted rollback reverts cleanly, and interrupted /etc/issue switch recovers.
    setup_gentoo_fixture(gentoo_stock_issue, "Keep MOTD\n", function(f, retain_v1, retain_v2, md5)
        local protected_before = snapshot_paths(f.root, gentoo_protected_paths)
        local issue = f.root .. "/etc/issue"
        local record = f.root .. "/var/lib/tamlinux/issue.json"
        local v1 = retain_v1()
        f.start(nil, v1)
        local v2 = retain_v2()

        -- Interrupted update v1 -> v2, then uninstall refused and rollback with wrong digest refused.
        T.contains(f.probe("start", { old = v1, new = v2, copy_failure = "interrupted" }).error, "interrupted")
        T.ok(exists(f.paths.pending))
        local r_un = cli({ "uninstall", "--root", f.root })
        T.eq(r_un.code, 1)
        T.contains(r_un.stderr, "resume or roll back the pending installation before uninstalling")
        local r_bad_rb = cli({ "rollback", "--root", f.root, "--digest", v2 })
        T.eq(r_bad_rb.code, 1)
        T.contains(r_bad_rb.stderr, "different rollback target")
        T.ok(exists(f.paths.pending))

        -- Colliding Portage package introduced while pending blocks resume and rollback.
        local ext_pkg = f.root .. "/var/db/pkg/app-misc/ext-pkg-1.0"
        f.write(ext_pkg .. "/CONTENTS", "obj /etc/profile.d/tamlinux.sh " .. md5 .. " 1700000001\n", "644")
        local r_res_col = cli({ "resume", "--root", f.root })
        T.eq(r_res_col.code, 1)
        T.contains(r_res_col.stderr, "owned by Portage package app-misc/ext-pkg")
        local r_rb_col = cli({ "rollback", "--root", f.root })
        T.eq(r_rb_col.code, 1)
        T.contains(r_rb_col.stderr, "owned by Portage package app-misc/ext-pkg")
        T.eq(P.read(f.root .. "/etc/profile.d/tamlinux.sh"), "# profile v1\n")

        -- Removing the colliding Portage package lets resume complete cleanly to v2.
        P.remove_tree(ext_pkg)
        local r_res = cli({ "resume", "--root", f.root })
        T.eq(r_res.code, 0, r_res.stdout .. r_res.stderr)
        T.eq(exists(f.paths.pending), false)
        T.eq(f.probe("current").current, v2)
        T.eq(P.read(issue), make_gentoo_shown("0.8.10"))
        T.eq(snapshot_paths(f.root, gentoo_protected_paths), protected_before)

        -- Interrupted rollback v2 -> v1 undone by complete(true) restores v2.
        T.contains(f.probe("start", { old = v2, new = v1, copy_failure = "interrupted" }).error, "interrupted")
        T.eq(f.probe("complete", { reverse = true }).error, nil)
        T.eq(f.probe("current").current, v2)
        T.eq(P.read(issue), make_gentoo_shown("0.8.10"))

        -- Interrupted update v2 -> v1 rolled back via CLI stays on v2.
        T.contains(f.probe("start", { old = v2, new = v1, copy_failure = "interrupted" }).error, "interrupted")
        local r_rb = cli({ "rollback", "--root", f.root })
        T.eq(r_rb.code, 0, r_rb.stdout .. r_rb.stderr)
        T.eq(exists(f.paths.pending), false)
        T.eq(f.probe("current").current, v2)
        T.eq(P.read(issue), make_gentoo_shown("0.8.10"))

        -- Interrupted /etc/issue switch recovers cleanly on next switch.
        files.write_json(record, {
            original = gentoo_stock_issue,
            before = make_gentoo_shown("0.8.10"),
            welcome = make_gentoo_shown("0.8.9"),
        })
        f.start(v2, v1)
        T.eq(P.read(issue), make_gentoo_shown("0.8.9"))
        T.eq(snapshot_paths(f.root, gentoo_protected_paths), protected_before)

        -- Direct Portage collision on integration file blocks update, rollback, and uninstall.
        f.write(ext_pkg .. "/CONTENTS", "obj /etc/profile.d/tamlinux.sh " .. md5 .. " 1700000002\n", "644")
        local ok_upd, err_upd = pcall(f.start, v1, v2)
        T.eq(ok_upd, false)
        T.contains(tostring(err_upd), "owned by Portage package app-misc/ext-pkg")
        T.eq(P.read(f.root .. "/etc/profile.d/tamlinux.sh"), "# profile v1\n")
        T.contains(tostring(f.probe("uninstall").error), "owned by Portage package app-misc/ext-pkg")
        P.remove_tree(ext_pkg)

        -- Merged-usr alias collision (/bin/tam -> usr/bin/tam) blocks update and uninstall.
        run({ "ln", "-s", "usr/bin", f.root .. "/bin" })
        local ext_bin = f.root .. "/var/db/pkg/app-misc/ext-bin-1.0"
        f.write(ext_bin .. "/CONTENTS", "obj /bin/tam " .. md5 .. " 1700000003\n", "644")
        ok_upd, err_upd = pcall(f.start, v1, v2)
        T.eq(ok_upd, false)
        T.contains(tostring(err_upd), "owned by Portage package app-misc/ext-bin")
        T.contains(tostring(f.probe("uninstall").error), "owned by Portage package app-misc/ext-bin")
        P.remove_tree(ext_bin)

        -- Mid-merge Portage directory fails closed on update, rollback, and uninstall.
        local merging = f.root .. "/var/db/pkg/app-misc/-MERGING-demo-1.0"
        f.write(merging .. "/CONTENTS", "", "644")
        ok_upd, err_upd = pcall(f.start, v1, v2)
        T.eq(ok_upd, false)
        T.contains(tostring(err_upd), "incomplete Portage transaction")
        T.contains(tostring(f.probe("uninstall").error), "incomplete Portage transaction")
        P.remove_tree(merging)

        -- Modified integration file blocks update and uninstall without overwriting the admin edit.
        P.write(f.root .. "/etc/profile.d/tamlinux.sh", "admin edit\n")
        ok_upd, err_upd = pcall(f.start, v1, v2)
        T.eq(ok_upd, false)
        T.contains(tostring(err_upd), "unmanaged or modified destination")
        T.contains(tostring(f.probe("uninstall").error), "unmanaged or modified destination")
        T.eq(P.read(f.root .. "/etc/profile.d/tamlinux.sh"), "admin edit\n")
        P.write(f.root .. "/etc/profile.d/tamlinux.sh", "# profile v1\n")

        -- Non-colliding external Portage package leaves update, rollback, and uninstall working.
        local ext_tool = f.root .. "/var/db/pkg/app-misc/ext-tool-1.0"
        f.write(ext_tool .. "/CONTENTS", "obj /usr/bin/ext-tool " .. md5 .. " 1700000004\n", "644")
        f.start(v1, v2)
        f.start(v2, v1)
        T.eq(f.probe("uninstall").error, nil)
        T.eq(P.read(issue), gentoo_stock_issue)
        T.eq(exists(record), false)
        T.eq(exists(ext_tool .. "/CONTENTS"), true)
        T.eq(snapshot_paths(f.root, gentoo_protected_paths), protected_before)
    end)
end)

S.test("manifest allows vendor modprobe.d drop-ins such as nouveau atomic KMS", function()
    local manifest = require("tam_grow.manifest")
    T.eq(manifest.allowed("usr/lib/modprobe.d/50-tamlinux-nouveau.conf"), true)
    T.eq(manifest.allowed("etc/modprobe.d/50-tamlinux-nouveau.conf"), false)
end)

S.test("parse_verbosity handles -q, -v, -vv, --verbosity 0..3 and rejects invalid values", function()
    local main = require("tam_grow.main")
    local level, rest = main.parse_verbosity({ "apply", "--root", "/" })
    T.eq(level, 1)
    T.eq(rest, { "apply", "--root", "/" })

    level, rest = main.parse_verbosity({ "apply", "-q", "--root", "/" })
    T.eq(level, 0)
    T.eq(rest, { "apply", "--root", "/" })

    level, rest = main.parse_verbosity({ "apply", "--quiet" })
    T.eq(level, 0)
    T.eq(rest, { "apply" })

    level, rest = main.parse_verbosity({ "apply", "-v", "--root", "/" })
    T.eq(level, 2)
    T.eq(rest, { "apply", "--root", "/" })

    level, rest = main.parse_verbosity({ "apply", "-v", "--verbose" })
    T.eq(level, 3)
    T.eq(rest, { "apply" })

    level, rest = main.parse_verbosity({ "apply", "-vv" })
    T.eq(level, 3)
    T.eq(rest, { "apply" })

    level, rest = main.parse_verbosity({ "apply", "--verbosity", "2", "--root", "/" })
    T.eq(level, 2)
    T.eq(rest, { "apply", "--root", "/" })

    level, rest = main.parse_verbosity({ "apply", "--verbosity=3" })
    T.eq(level, 3)
    T.eq(rest, { "apply" })

    level, rest = main.parse_verbosity({ "apply", "--", "-v" })
    T.eq(level, 1)
    T.eq(rest, { "apply", "--", "-v" })

    local ok, err = pcall(main.parse_verbosity, { "apply", "--verbosity", "4" })
    T.eq(ok, false)
    T.ok(tostring(err):find("invalid --verbosity level", 1, true) ~= nil, tostring(err))

    ok, err = pcall(main.parse_verbosity, { "apply", "--verbosity=abc" })
    T.eq(ok, false)
    T.ok(tostring(err):find("invalid --verbosity level", 1, true) ~= nil, tostring(err))
end)

S.test("transaction apply verbosity levels 0..3 dial reporting from quiet to per-file", function()
    local function run_at_level(level)
        local lines = {}
        T.with_tempdir(function(dir)
            local root = dir .. "/root"
            local stage = dir .. "/stage"
            run({ "mkdir", "-p", root, stage .. "/payload/" .. manifest.payload_current .. "/bin",
                stage .. "/payload/etc/profile.d" })
            P.write(stage .. "/payload/" .. manifest.payload_current .. "/bin/tam", "bin-1")
            P.write(stage .. "/payload/etc/profile.d/tamlinux.sh", "profile-1")
            run({ "chmod", "755", stage .. "/payload/" .. manifest.payload_current .. "/bin/tam",
                stage .. "/payload/etc/profile.d/tamlinux.sh" })
            local mpath = stage .. "/manifest.json"
            files.write_json(mpath, { version = "0.8.5", files = manifest.inventory(stage .. "/payload") })
            local digest = assert(sha256.file(mpath))
            transaction.run("install", {
                root = root, stage = stage, digest = digest,
                verbosity = level,
                write = function(msg) lines[#lines + 1] = msg end,
            })
        end)
        return table.concat(lines, "\n")
    end

    local out0 = run_at_level(0)
    T.eq(out0, "")

    local out1 = run_at_level(1)
    T.ok(out1:find("Importing cultivar (1 cultivar, 1 integration files)...", 1, true) ~= nil, out1)
    T.ok(out1:find("Updating integration files...", 1, true) ~= nil, out1)
    T.ok(out1:find("Activating cultivar generation", 1, true) ~= nil, out1)
    T.ok(out1:find("Installed Tamlinux 0.8.5", 1, true) ~= nil, out1)
    T.eq(out1:find("Import complete", 1, true), nil)
    T.eq(out1:find("  copy bin/tam", 1, true), nil)

    local out2 = run_at_level(2)
    T.ok(out2:find("Import complete (", 1, true) ~= nil, out2)
    T.ok(out2:find("  + etc/profile.d/tamlinux.sh", 1, true) ~= nil, out2)
    T.ok(out2:find("  link usr/bin/tam ->", 1, true) ~= nil, out2)
    T.ok(out2:find("Apply complete in ", 1, true) ~= nil, out2)
    T.eq(out2:find("  copy bin/tam", 1, true), nil)

    local out3 = run_at_level(3)
    T.ok(out3:find("  copy bin/tam", 1, true) ~= nil, out3)
    T.ok(out3:find("  verify bin/tam", 1, true) ~= nil, out3)
    T.ok(out3:find("Apply complete in ", 1, true) ~= nil, out3)
end)

S.test("check_console skips only when no login session is possible", function()
    local function check(marker, sessions)
        local calls = 0
        local ok, err
        T.with_tempdir(function(run_dir)
            if marker then run({ "mkdir", "-p", fs.dirname(run_dir .. "/systemd/" .. marker) }) end
            if marker then run({ marker:sub(-1) == "2" and "touch" or "mkdir", run_dir .. "/systemd/" .. marker }) end
            ok, err = pcall(transaction.check_console, {
                run_dir = run_dir,
                command = function(argv)
                    calls = calls + 1
                    if not sessions then error("loginctl failed", 0) end
                    if argv[3] == "list-sessions" then return sessions.list end
                    return sessions.kind .. "\n"
                end,
            })
        end)
        return ok, tostring(err), calls
    end

    -- Nothing at all, then the empty directory that package hooks leave.
    local ok, err, calls = check(nil)
    T.eq(ok, true, err)
    T.eq(calls, 0)
    ok, err, calls = check("sessions")
    T.eq(ok, true, err)
    T.eq(calls, 0)

    -- "system" is systemd's marker; a session file alone is elogind.
    for _, marker in ipairs({ "system", "sessions/2" }) do
        ok, err = check(marker)
        T.eq(ok, false)
        T.contains(err, "loginctl failed")

        ok, err = check(marker, { list = "2 1000 fred seat0\n", kind = "wayland" })
        T.eq(ok, false)
        T.contains(err, "end the graphical session before continuing")

        ok, err, calls = check(marker, { list = "1 1000 fred seat0\n", kind = "tty" })
        T.eq(ok, true, err)
        T.eq(calls, 2)

        ok, err = check(marker, { list = "" })
        T.eq(ok, true, err)
    end
end)

S.test("B8: check_console detects a desktop started from a text console via /proc", function()
    T.with_tempdir(function(tmp)
        local proc_dir = tmp .. "/proc"
        local run_dir = tmp .. "/run"
        run({ "mkdir", "-p", proc_dir .. "/101", proc_dir .. "/102", run_dir .. "/systemd/sessions" })
        -- A console shell (tam-clam) inside versions/ is not a graphical desktop.
        assert(fs.symlink("/usr/lib/tamlinux/versions/" .. string.rep("a", 64) .. "/bin/tam-clam", proc_dir .. "/101/exe"))
        local ok, err = pcall(transaction.check_console, { proc_dir = proc_dir, run_dir = run_dir })
        T.eq(ok, true, tostring(err))

        -- A compositor (tam-pane) started from a tty session must be caught even with no graphical loginctl session.
        assert(fs.symlink("/usr/lib/tamlinux/versions/" .. string.rep("a", 64) .. "/bin/tam-pane", proc_dir .. "/102/exe"))
        ok, err = pcall(transaction.check_console, { proc_dir = proc_dir, run_dir = run_dir })
        T.eq(ok, false)
        T.contains(tostring(err), "end the graphical session before continuing")
    end)
end)

S.test("B8: prune keeps any version with a running process even when not current, previous, or anchor", function()
    fixture(function(f)
        T.with_tempdir(function(proc_dir)
            local system = transaction.new(f.root, { proc_dir = proc_dir, verbosity = 0 })
            local digests = {}
            digests[1] = f.retain("0.8.1", { [f.payload .. "/bin/tam-pane"] = "pane-1" })
            system:start(nil, digests[1])

            -- Pretend a desktop is still running from digests[1].
            run({ "mkdir", "-p", proc_dir .. "/4242" })
            assert(fs.symlink("/usr/lib/tamlinux/versions/" .. digests[1] .. "/bin/tam-pane", proc_dir .. "/4242/exe"))

            digests[2] = f.retain("0.8.2", { [f.payload .. "/bin/tam-pane"] = "pane-2" })
            system:start(digests[1], digests[2])
            digests[3] = f.retain("0.8.3", { [f.payload .. "/bin/tam-pane"] = "pane-3" })
            system:start(digests[2], digests[3])

            -- digests[1] is neither current (digests[3]), previous (digests[2]), nor anchor,
            -- yet must be retained while /proc/4242/exe points into it.
            T.eq(exists(f.paths.versions .. "/" .. digests[1]), true)

            -- Once the process exits, a subsequent prune removes digests[1].
            assert(fs.unlink(proc_dir .. "/4242/exe"))
            system:prune(system:current())
            T.eq(exists(f.paths.versions .. "/" .. digests[1]), false)
        end)
    end)
end)

S.test("manifest allows only ffi.so and bit.so in usr/lib/lua/5.5", function()
    T.eq(manifest.allowed("usr/lib/lua/5.5/ffi.so"), true)
    T.eq(manifest.allowed("usr/lib/lua/5.5/bit.so"), true)
    T.eq(manifest.allowed("usr/lib/lua/5.5/evil.so"), false)
    T.eq(manifest.allowed("usr/lib/lua/5.5/sub/ffi.so"), false)
end)

S.test("tam-moon binary and Lua 5.5 C modules install, roll back, and uninstall cleanly", function()
    fixture(function(f)
        local older = f.retain("0.8.5", {
            [f.payload .. "/bin/tam"] = "tam-old",
            ["etc/profile.d/tamlinux.sh"] = "profile-old",
        })
        f.start(nil, older)
        local with_moon = f.retain("0.8.6", {
            [f.payload .. "/bin/tam"] = "tam-new",
            [f.payload .. "/bin/tam-moon"] = "moon-bin",
            ["usr/lib/lua/5.5/ffi.so"] = "ffi-so",
            ["usr/lib/lua/5.5/bit.so"] = "bit-so",
            ["etc/profile.d/tamlinux.sh"] = "profile-new",
        })
        f.start(older, with_moon)
        T.eq(P.read(f.root .. "/" .. f.payload .. "/bin/tam-moon"), "moon-bin")
        T.eq(run({ "readlink", f.root .. "/usr/bin/tamlinux" }), "/" .. f.payload .. "/bin\n")
        T.eq(P.read(f.root .. "/usr/lib/lua/5.5/ffi.so"), "ffi-so")
        T.eq(P.read(f.root .. "/usr/lib/lua/5.5/bit.so"), "bit-so")

        -- Rolling back to an older cultivar without tam-moon removes ffi.so/bit.so cleanly.
        f.start(with_moon, older)
        T.eq(exists(f.root .. "/usr/lib/lua/5.5/ffi.so"), false)
        T.eq(exists(f.root .. "/usr/lib/lua/5.5/bit.so"), false)
        T.eq(exists(f.root .. "/" .. f.payload .. "/bin/tam-moon"), false)

        -- Re-applying and uninstalling removes everything cleanly.
        f.start(older, with_moon)
        T.eq(P.read(f.root .. "/usr/lib/lua/5.5/ffi.so"), "ffi-so")
        T.eq(f.probe("uninstall").error, nil)
        T.eq(exists(f.root .. "/usr/lib/lua/5.5/ffi.so"), false)
        T.eq(exists(f.root .. "/usr/lib/lua/5.5/bit.so"), false)
    end)
end)

return S
