local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local fs = require("tam.posix")
local json = require("tam.json")
local sha256 = require("tam.sha256")
local build = require("tam_grow.build")
local files = require("tam_grow.files")
local main = require("tam_grow.main")
local manifest = require("tam_grow.manifest")
local session = require("tam_grow.session")
local transaction = require("tam_grow.transaction")
local S = T.suite("Grow session settings")

local function run(argv, opts)
    local r = P.run(argv, opts)
    T.eq(r.code, 0, r.stderr)
    return r.stdout
end
local function file(path, text, mode)
    run({ "mkdir", "-p", path:match("^(.*)/[^/]+$") })
    P.write(path, text)
    run({ "chmod", mode or "644", path })
end
local function write_json(path, value) file(path, json.encode(value) .. "\n") end
local function exists(path) return P.run({ "test", "-e", path }).code == 0 end

local PAYLOAD = manifest.payload_current
local REQUIRED = session.required
local PORTALS = session.portal
local STOCK = session.stock_portals

local APPLY_LUA = [[#!/usr/bin/env lua5.5
local home = assert(os.getenv("HOME"))
local path = home .. "/.bashrc"
local f = io.open(path, "r")
local text = f and f:read("*a") or ""
if f then f:close() end
if not text:find("# >>> tamlinux env >>>", 1, true) then
    local out = assert(io.open(path, "w"))
    out:write(text .. "\n# >>> tamlinux env >>>\n# <<< tamlinux env <<<\n")
    out:close()
end
]]

local function seed(stage)
    local runtime = stage .. "/payload/" .. PAYLOAD
    local session_dir = runtime .. "/share/tamlinux/session"
    run({ "mkdir", "-p", session_dir })
    local defaults = runtime .. "/defaults/home"
    local texts = {
        [[local code, err = tp.read_file("/usr/lib/tamlinux/current/share/tamlinux/session/tam-pane.lua")
assert(code, err)
assert(load(code, "@/usr/lib/tamlinux/current/share/tamlinux/session/tam-pane.lua", "t"))()
]],
    }
    T.eq(#REQUIRED, #texts)
    for i, relative in ipairs(REQUIRED) do file(defaults .. "/.config/" .. relative, texts[i]) end
    file(runtime .. "/share/tamlinux/user-defaults/apply", APPLY_LUA, "644")
    return runtime, defaults
end

local function seal(stage, data)
    local receipt = {}
    for k, v in pairs(data) do receipt[k] = v end
    receipt.files = manifest.inventory(stage .. "/payload")
    local path = stage .. "/manifest.json"
    files.write_json(path, receipt)
    return assert(sha256.file(path))
end

local function install(base, root, stage)
    local checkout, bud = base .. "/tamlinux", base .. "/tam-bud"
    run({ "mkdir", "-p", checkout, bud .. "/grow" })
    run({ "cp", "Makefile", bud .. "/Makefile" })
    run({ "cp", "grow/main.lua", bud .. "/grow" })
    run({ "cp", "-R", "grow/lua", bud .. "/grow/lua" })
    run({ "mkdir", "-p", bud .. "/grow/lua/tam" })
    for _, name in ipairs({ "cli", "json", "posix", "proc", "sha256" }) do
        run({ "cp", "../libtam/lua/tam/" .. name .. ".lua", bud .. "/grow/lua/tam" })
    end
    local function commit(dir)
        local function git(...)
            return run({ "/usr/bin/git", "-C", dir, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                "-c", "commit.gpgsign=false", ... }):gsub("\n+$", "")
        end
        git("init", "--quiet")
        git("add", "--all")
        git("commit", "--quiet", "--allow-empty", "-m", "Fixture")
        return git("rev-parse", "HEAD")
    end
    local pins = {}
    for _, name in ipairs(build.components) do
        run({ "mkdir", "-p", base .. "/" .. name })
        pins[name] = commit(base .. "/" .. name)
    end
    write_json(bud .. "/source-build.json", { tam_alot_revision = pins["tam-alot"] })
    pins["tam-bud"] = commit(bud)
    P.write(checkout .. "/VERSION", "0.8.0\n")
    local lock = checkout .. "/components.lock"
    local entries = {}
    for _, name in ipairs(build.components) do entries[#entries + 1] = name .. " " .. pins[name] .. "\n" end
    local original = table.concat(entries)
    P.write(lock, original)
    commit(checkout)
    local legacy = original:gsub("tam%-twig ", "tam-dock ")
    P.write(lock, legacy)
    local prior = commit(checkout)
    T.eq(pcall(build.revisions, base, checkout, prior), false)
    P.write(lock, legacy .. "tam-twig " .. pins["tam-twig"] .. "\n")
    local duplicate = commit(checkout)
    local dup_ok, dup_err = pcall(build.revisions, base, checkout, duplicate)
    T.eq(dup_ok, false)
    T.contains(tostring(dup_err), "invalid component pin")
    P.write(lock, original)
    pins.tamlinux = commit(checkout)

    local bindir = stage .. "/payload/" .. PAYLOAD .. "/bin"
    run({ "mkdir", "-p", bindir })
    for _, name in ipairs({ "tam-copy", "tam-paste", "wl-copy", "wl-paste" }) do
        file(bindir .. "/" .. name, "#!/bin/sh\nexit 0\n", "755")
    end
    local digest = seal(stage, { version = "0.8.0", components = pins })
    local work = base .. "/build"
    run({ "mkdir", "-p", work .. "/stages" })
    local retained = work .. "/stages/" .. digest
    assert(os.rename(stage, retained))
    run({ "ln", "-s", retained, work .. "/build" })
    run({ "/usr/bin/make", "grow-install", "REPOS=" .. base, "SOURCE_ROOT=" .. root, "GROW_WORK=" .. work },
        { cwd = bud })
    local system = transaction.new(root)
    return { active = system.active, pending = system.pending, runtime = system.runtime }
end

local function lua_ready(defaults, active, pending, env, opts)
    opts = opts or {}
    local reloads = 0
    local dependencies = {
        reload_units = function()
            reloads = reloads + 1
            if opts.interrupt then error("reload interrupted", 0) end
        end,
        apply_defaults = function(path)
            run({ "/usr/bin/lua5.5", "-E", path }, { env = env, clear_env = true })
        end,
    }
    local ok, reason = pcall(function()
        local settings = session.new(env, dependencies)
        for _ = 1, opts["repeat"] or 1 do session.ready(settings, defaults, active, pending) end
    end)
    return { error = not ok and reason or nil, reloads = reloads }
end

S.test("clean staged Make install and retry reload", function()
    T.with_tempdir(function(base)
        local home, root = base .. "/home", base .. "/root"
        local config = home .. "/settings"
        run({ "mkdir", "-p", config, root })
        local shell = home .. "/.bashrc"
        file(shell, "# existing shell setup\n")
        local flags = config .. "/chromium-flags.conf"
        run({ "ln", "-s", home .. "/external-flags", flags })
        local stage = base .. "/first"
        seed(stage)
        local system = install(base .. "/clones", root, stage)
        local env = { HOME = home, XDG_CONFIG_HOME = config }
        local defaults = system.runtime .. "/defaults/home"
        local function call(opts) return lua_ready(defaults, system.active, system.pending, env, opts) end
        T.contains(call({ interrupt = true }).error, "reload interrupted")
        T.eq(call({ ["repeat"] = 2 }).reloads, 1)
        run({ "test", "-L", flags })
        local shell_text = P.read(shell)
        local _, existing = shell_text:gsub("# existing shell setup", "")
        local _, linked = shell_text:gsub("# >>> tamlinux env >>>", "")
        T.eq(existing, 1)
        T.eq(linked, 1)
        T.eq(run({ "stat", "-c", "%u", config .. "/" .. REQUIRED[1] }), run({ "id", "-u" }))
        write_json(system.pending, { test = true })
        T.contains(call().error, "installation is incomplete")
    end)
end)

S.test("native portal removes stock preference and preserves user changes", function()
    T.with_tempdir(function(base)
        local home = base .. "/home"
        run({ "mkdir", home })
        local _, defaults = seed(base .. "/current")
        local active, pending = base .. "/active.json", base .. "/pending.json"
        local preference = home .. "/.config/" .. PORTALS
        local function switch(version, selected, count)
            write_json(active, { current = version:rep(64) })
            T.eq(lua_ready(selected, active, pending, { HOME = home }, { ["repeat"] = count }).error, nil)
        end
        file(preference, STOCK)
        switch("b", defaults, 2)
        T.eq(exists(preference), false)
        local custom = STOCK:gsub("default=gtk", "default=custom")
        P.write(preference, custom)
        switch("b", defaults)
        T.eq(P.read(preference), custom)
    end)
end)

S.test("pane requires native settings and preserves legacy user files", function()
    T.with_tempdir(function(base)
        local home, root = base .. "/home", base .. "/root"
        local config, stage = home .. "/settings", base .. "/first"
        run({ "mkdir", "-p", config, root })
        seed(stage)
        local system = install(base .. "/clones", root, stage)
        local env = { HOME = home, XDG_CONFIG_HOME = config }
        local function call()
            return lua_ready(system.runtime .. "/defaults/home", system.active, system.pending, env)
        end
        T.eq(call().error, nil)
        local pane = config .. "/tamlinux/session/tam-pane.lua"
        local legacy = config .. "/tamlinux/session/hyprland.lua"
        file(legacy, "personal configuration")
        P.write(pane, "")
        T.contains(call().error, "tam-pane.lua")
        T.eq(P.read(legacy), "personal configuration")
    end)
end)

S.test("apply_defaults dispatches lua and executable scripts by shebang", function()
    T.with_tempdir(function(base)
        local home = base .. "/home"
        run({ "mkdir", home })
        local settings = session.new({ HOME = home })
        local marker = base .. "/marker"
        local lua_helper = base .. "/apply.lua"
        file(lua_helper, ('#!/usr/bin/env lua\nlocal f = assert(io.open(%q, "w"))\nf:write("lua")\nf:close()\n'):format(marker), "644")
        settings.dependencies.apply_defaults(lua_helper)
        T.eq(P.read(marker), "lua")

        local lua55_helper = base .. "/apply55.lua"
        file(lua55_helper, ('#!/usr/bin/env lua5.5\nlocal f = assert(io.open(%q, "w"))\nf:write("lua55")\nf:close()\n'):format(marker), "644")
        settings.dependencies.apply_defaults(lua55_helper)
        T.eq(P.read(marker), "lua55")

        local sh_helper = base .. "/apply.sh"
        file(sh_helper, ('#!/bin/sh\nprintf sh > %q\n'):format(marker), "755")
        settings.dependencies.apply_defaults(sh_helper)
        T.eq(P.read(marker), "sh")
    end)
end)

S.test("non-systemd detection handles OpenRC, runit, and systemd precedence", function()
    T.with_tempdir(function(base)
        local arch = base .. "/arch"
        run({ "mkdir", "-p", arch .. "/run/systemd/system" })
        T.eq(session.non_systemd_init(arch), false)

        local openrc = base .. "/openrc"
        file(openrc .. "/sbin/openrc", "", "755")
        T.eq(session.non_systemd_init(openrc), true)

        local gentoo_openrc = base .. "/gentoo-openrc"
        file(gentoo_openrc .. "/usr/bin/openrc", "", "755")
        T.eq(session.non_systemd_init(gentoo_openrc), true)

        local void_bin = base .. "/void-bin"
        file(void_bin .. "/usr/bin/runit", "", "755")
        T.eq(session.non_systemd_init(void_bin), true)

        local void_etc = base .. "/void-etc"
        run({ "mkdir", "-p", void_etc .. "/etc/runit" })
        T.eq(session.non_systemd_init(void_etc), true)

        -- Running systemd wins even when runit or OpenRC files are present.
        run({ "mkdir", "-p", void_bin .. "/run/systemd/system" })
        T.eq(session.non_systemd_init(void_bin), false)
        run({ "mkdir", "-p", gentoo_openrc .. "/run/systemd/system" })
        T.eq(session.non_systemd_init(gentoo_openrc), false)

        -- Reloading units on Void runit is a no-op (never invokes systemctl).
        local deps = session.default_dependencies(void_etc)
        deps.reload_units()
    end)
end)

S.test("CLI accepts the optional session flag", function()
    local orig_new, orig_ready = session.new, session.ready
    local calls = 0
    session.new = function() return {} end
    session.ready = function() calls = calls + 1 end
    local function invoke(flags)
        local argv = { "session-ready" }
        for _, f in ipairs(flags) do argv[#argv + 1] = f end
        return pcall(main.run, argv, "/usr/lib/tamlinux/current/lib/tamlinux/grow", "/usr/lib/tamlinux/current/lib/tamlinux/grow/main.lua")
    end
    local ok1, err1 = invoke({})
    local ok2, err2 = invoke({ "--session", "pane" })
    local bad = {}
    for _, flags in ipairs({ { "--session" }, { "--session", "hyprland" }, { "--session", "sway" }, { "--unknown" } }) do
        local ok = invoke(flags)
        bad[#bad + 1] = ok
    end
    session.new, session.ready = orig_new, orig_ready
    T.ok(ok1, tostring(err1))
    T.ok(ok2, tostring(err2))
    T.eq(calls, 2)
    T.eq(bad, { false, false, false, false })
end)

return S
