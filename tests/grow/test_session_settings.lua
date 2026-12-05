local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;" .. package.path
local json = require("json")
local session = require("tam_grow.session")
local S = T.suite("Grow session settings")

local function run(argv, opts)
    local r = P.run(argv, opts)
    T.eq(r.code, 0, r.stderr)
    return r.stdout
end
local function probe(action, spec, script)
    return json.decode(run({ "/usr/bin/python3", "-B", "tests/grow/" .. (script or "session_probe.py"), action },
        { stdin = json.encode(spec or {}), env = { PYTHONPATH = "grow" } }))
end
local function file(path, text)
    run({ "mkdir", "-p", path:match("^(.*)/[^/]+$") })
    P.write(path, text)
    run({ "chmod", "644", path })
end
local function write_json(path, value) file(path, json.encode(value) .. "\n") end
local function exists(path) return P.run({ "test", "-e", path }).code == 0 end
local constants = probe("constants")

local function seed(stage)
    local runtime = stage .. "/payload/" .. constants.payload
    local session = runtime .. "/share/tamlinux/session"
    run({ "mkdir", "-p", session })
    run({ "cp", "grow/session_settings.py", session })
    local defaults = runtime .. "/defaults/home"
    local texts = {
        [[local code, err = tp.read_file("/usr/lib/tamlinux/current/share/tamlinux/session/tam-pane.lua")
assert(code, err)
assert(load(code, "@/usr/lib/tamlinux/current/share/tamlinux/session/tam-pane.lua", "t"))()
]],
        constants.stock,
        ". /usr/lib/tamlinux/current/share/tamlinux/session/uwsm-env\n",
    }
    T.eq(#constants.required, #texts)
    for i, relative in ipairs(constants.required) do file(defaults .. "/.config/" .. relative, texts[i]) end
    run({ "cp", "-r", "../tam-stem/src/desktop/user-defaults", runtime .. "/share/tamlinux/user-defaults" })
    run({ "find", runtime, "-type", "f", "-exec", "chmod", "644", "{}", "+" })
    return runtime, defaults
end

local function install(base, root, stage)
    local checkout, bud = base .. "/tamlinux", base .. "/tam-bud"
    run({ "mkdir", "-p", checkout, bud .. "/grow" })
    run({ "cp", "Makefile", bud .. "/Makefile" })
    run({ "cp", "grow/main.lua", bud .. "/grow" })
    run({ "cp", "-R", "grow/lua", bud .. "/grow/lua" })
    run({ "mkdir", "-p", bud .. "/grow/lua/lib" })
    for _, name in ipairs({ "cli", "json", "posix", "proc", "sha256" }) do
        run({ "cp", "tools/lib/" .. name .. ".lua", bud .. "/grow/lua/lib" })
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
    for _, name in ipairs(constants.components) do
        run({ "mkdir", "-p", base .. "/" .. name })
        pins[name] = commit(base .. "/" .. name)
    end
    write_json(bud .. "/source-build.json", { tam_alot_revision = pins["tam-alot"] })
    pins["tam-bud"] = commit(bud)
    local lock = checkout .. "/components.lock"
    local entries = {}
    for _, name in ipairs(constants.components) do entries[#entries + 1] = name .. " " .. pins[name] .. "\n" end
    local original = table.concat(entries)
    P.write(lock, original)
    commit(checkout)
    local legacy = original:gsub("tam%-twig ", "tam-dock ")
    P.write(lock, legacy)
    local prior = commit(checkout)
    T.eq(probe("revisions", { base = base, version = prior })["tam-dock"], pins["tam-twig"])
    P.write(lock, legacy .. "tam-twig " .. pins["tam-twig"] .. "\n")
    local duplicate = commit(checkout)
    T.contains(probe("revisions", { base = base, version = duplicate }).error, "exactly one")
    P.write(lock, original)
    pins.tamlinux = commit(checkout)

    local bindir = stage .. "/payload/" .. constants.payload .. "/bin"
    run({ "mkdir", "-p", bindir })
    for _, name in ipairs({ "tam-copy", "tam-paste", "wl-copy", "wl-paste" }) do
        file(bindir .. "/" .. name, "#!/bin/sh\nexit 0\n")
        run({ "chmod", "755", bindir .. "/" .. name })
    end
    local digest = assert(probe("seal", { stage = stage, manifest = {
        version = stage:match("[^/]+$"), components = pins,
    } }, "preflight_probe.py").digest)
    local work = base .. "/build"
    run({ "mkdir", "-p", work .. "/stages" })
    local retained = work .. "/stages/" .. digest
    assert(os.rename(stage, retained))
    run({ "ln", "-s", retained, work .. "/build" })
    run({ "/usr/bin/make", "grow-install", "REPOS=" .. base, "SOURCE_ROOT=" .. root, "GROW_WORK=" .. work },
        { cwd = bud })
    return probe("paths", { root = root })
end

local function ready(defaults, active, pending, env, opts)
    opts = opts or {}
    opts.defaults, opts.active, opts.pending, opts.env = defaults, active, pending, env
    return probe("ready", opts)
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
            run({ "/usr/bin/python3", "-I", path }, { env = env, clear_env = true })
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
        T.eq(run({ "stat", "-c", "%u", config .. "/" .. constants.required[1] }), run({ "id", "-u" }))
        write_json(system.pending, { test = true })
        T.contains(call().error, "installation is incomplete")
    end)
end)

S.test("native portal retires stock preference and rollback restores it", function()
    T.with_tempdir(function(base)
        local home = base .. "/home"
        run({ "mkdir", home })
        local _, legacy = seed(base .. "/old")
        local native, defaults = seed(base .. "/current")
        assert(os.remove(defaults .. "/.config/" .. constants.portals))
        file(native .. "/bin/xdg-desktop-portal-tamlinux", "")
        local active, pending = base .. "/active.json", base .. "/pending.json"
        local preference = home .. "/.config/" .. constants.portals
        local function switch(version, selected, count, prepare)
            write_json(active, { current = version:rep(64) })
            T.eq((prepare or lua_ready)(selected, active, pending, { HOME = home }, { ["repeat"] = count }).error, nil)
        end
        switch("a", legacy, nil, ready)
        T.eq(P.read(preference), constants.stock)
        switch("b", defaults, 2)
        T.eq(exists(preference), false)
        switch("a", legacy)
        T.eq(P.read(preference), constants.stock)
        local custom = constants.stock:gsub("default=gtk", "default=custom")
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

S.test("CLI accepts the optional session flag", function()
    T.eq(probe("cli", { flags = json.array() }).session, json.null)
    T.eq(probe("cli", { flags = { "--session", "pane" } }).session, "pane")
    for _, flags in ipairs({ { "--session" }, { "--session", "hyprland" }, { "--session", "sway" },
        { "--unknown" } }) do
        T.eq(probe("cli", { flags = flags }).type, "ValueError")
    end
end)

return S
