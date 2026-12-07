local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;" .. package.path
local json = require("json")
local preflight = require("tam_grow.preflight")
local S = T.suite("Grow preflight")
local out = { PYTHONPATH = "grow" }

local function good(r)
    T.eq(r.code, 0, r.stderr)
    return r.stdout
end
local function cmd(argv, opts) return good(P.run(argv, opts)) end
local function probe(action, data, env)
    env = env or {}
    env.PYTHONPATH = out.PYTHONPATH
    return json.decode(cmd({ "/usr/bin/python3", "-B", "tests/grow/preflight_probe.py", action },
        { stdin = json.encode(data or {}), env = env }))
end
local function file(path, text, mode)
    cmd({ "mkdir", "-p", path:match("^(.*)/[^/]+$") })
    P.write(path, text)
    cmd({ "chmod", mode or "644", path })
end
local function exists(path) return P.run({ "test", "-e", path }).code == 0 end
local function package_name(spec) return spec:match("^([^>=]+)") end

local function fixture(fn)
    if not exists("/usr/bin/pacman") then T.skip("requires native Pacman") end
    T.with_tempdir(function(root)
        local f = { root = root, release = root .. "/usr/lib/os-release", db = root .. "/var/lib/pacman/local" }
        file(f.release, "ID=arch\n")
        file(f.db .. "/ALPM_DB_VERSION", "9\n")
        function f.package(name, version, paths)
            local entry = f.db .. "/" .. name .. "-" .. version
            file(entry .. "/desc", ("%%NAME%%\n%s\n\n%%VERSION%%\n%s\n\n"):format(name, version))
            file(entry .. "/files", "%FILES%\n" .. table.concat(paths or {}, "\n") .. "\n\n")
        end
        function f.runtime(twig, env)
            local expected = probe("runtime", { root = root, twig = twig }, env)
            T.eq(preflight.runtime_problems(root), expected)
            return expected
        end
        function f.owned(...)
            local paths = { ... }
            local expected = probe("owner", { root = root, paths = paths })
            local ok, result = pcall(preflight.ownership_problems, root, paths)
            if expected.error then
                T.eq(ok, false)
                T.contains(result, expected.error)
            else
                T.eq(ok, true)
                T.eq(result, expected)
            end
            return expected
        end
        function f.install(action, ...)
            return P.run({ "/usr/bin/python3", "-I", "-B", "grow/transaction.py", action, "--root", root, ... })
        end
        fn(f)
    end)
end

local function providers(f, skip, include_minimum)
    local info, packages, paths = probe("providers"), {}, {}
    for name, spec in pairs(info.commands) do
        if name ~= skip then packages[spec], paths["usr/bin/" .. name] = true, "755" end
    end
    for path, spec in pairs(info.files) do packages[spec], paths[path] = true, "644" end
    local versions = {}
    for spec in pairs(packages) do
        local name = package_name(spec)
        local minimum = spec:match(">=(.+)$")
        if minimum or not versions[name] then versions[name] = minimum or "1" end
    end
    for name, minimum in pairs(versions) do f.package(name, (include_minimum and minimum or "99") .. "-1") end
    for path, mode in pairs(paths) do
        if path:match("^lib64/") and not exists(f.root .. "/lib64") then
            cmd({ "mkdir", "-p", f.root .. "/usr/lib" })
            cmd({ "ln", "-s", "usr/lib", f.root .. "/lib64" })
        end
        file(f.root .. "/" .. path, "", mode)
    end
end

S.test("absent legacy desktop does not block runtime", function()
    fixture(function(f)
        providers(f, "jq")
        local missing = f.runtime()
        T.contains(missing, "missing Arch package dependency: jq")
        T.contains(missing, "missing native executable /usr/bin/jq (Arch package: jq)")
        f.package("jq", "1-1")
        file(f.root .. "/usr/bin/jq", "", "755")
        T.eq(f.runtime(), {})
    end)
end)

S.test("native clipboard does not require wl-clipboard", function()
    fixture(function(f)
        T.not_contains(f.runtime(), "missing Arch package dependency: wl-clipboard")
        T.not_contains(table.concat(f.runtime(), "\n"), "/usr/bin/wl-copy ")
        T.not_contains(probe("missing", { root = f.root }), "wl-clipboard")
    end)
end)

S.test("staged clipboard programs must be executable", function()
    fixture(function()
        local path = probe("providers").payload .. "/bin/"
        local receipt = { components = { ["tam-twig"] = "commit" }, files = {} }
        for _, name in ipairs({ "tam-copy", "tam-paste", "wl-copy", "wl-paste" }) do
            receipt.files[path .. name] = { 493, "hash" }
        end
        T.eq(probe("clipboard", { receipt = receipt }), {})
        receipt.files[path .. "tam-paste"][1] = 420
        T.eq(probe("clipboard", { receipt = receipt }), { "tam-twig did not stage an executable tam-paste" })
    end)
end)

S.test("unsupported host", function()
    fixture(function(f)
        P.write(f.release, "ID=debian\n")
        T.contains(f.runtime()[1], "requires x86_64 Arch Linux")
    end)
end)

S.test("runtime tools require a native executable and its package", function()
    fixture(function(f)
        local localbin = f.root .. "/home/user/.local/bin"
        for _, tool in ipairs({ "jq", "grim" }) do
            T.contains(probe("providers").declared, tool)
            file(localbin .. "/" .. tool, "", "755")
            local path = "usr/bin/" .. tool
            local package = "missing Arch package dependency: " .. tool
            local native = "missing native executable /" .. path .. " (Arch package: " .. tool .. ")"
            local problems = f.runtime(false, { PATH = localbin })
            T.contains(problems, package)
            T.contains(problems, native)
            f.package(tool, "1-1", { path })
            problems = f.runtime()
            T.not_contains(problems, package)
            T.contains(problems, native)
            file(f.root .. "/" .. path, "", "755")
            problems = f.runtime()
            T.not_contains(problems, package)
            T.not_contains(problems, native)
        end
    end)
end)

S.test("default cursor needs installed theme data", function()
    fixture(function(f)
        file(f.root .. "/usr/share/icons/default/index.theme", "[Icon Theme]\nInherits=Adwaita\n")
        f.package("default-cursors", "3-1")
        local package = "missing Arch package dependency: adwaita-cursors"
        T.contains(f.runtime(), package)
        f.package("adwaita-cursors", "51.0-1")
        local cursor = "usr/share/icons/Adwaita/cursors/left_ptr"
        local missing = "missing native file /" .. cursor .. " (Arch package: adwaita-cursors)"
        T.contains(f.runtime(), missing)
        file(f.root .. "/" .. cursor, "")
        local final = f.runtime()
        T.not_contains(final, package)
        T.not_contains(final, missing)
    end)
end)

S.test("a local override cannot satisfy a native command", function()
    fixture(function(f)
        f.package("jq", "1.7-1", { "usr/bin/jq" })
        local localbin, system = f.root .. "/home/user/.local/bin", f.root .. "/usr/bin"
        file(localbin .. "/jq", "", "755")
        cmd({ "mkdir", system })
        cmd({ "ln", "-s", localbin .. "/jq", system .. "/jq" })
        T.contains(f.runtime(false, { PATH = localbin }), "missing native executable /usr/bin/jq (Arch package: jq)")
        file(system .. "/jq-real", "", "755")
        assert(os.remove(system .. "/jq"))
        cmd({ "ln", "-s", "jq-real", system .. "/jq" })
        T.not_contains(table.concat(f.runtime(), "\n"), "/usr/bin/jq ")
    end)
end)

S.test("unreadable package database fails closed", function()
    fixture(function(f)
        P.remove_tree(f.db)
        T.contains(f.owned("usr/bin/tam").error, "cannot read the local Pacman database")
    end)
end)

S.test("a missing destination can still be package-owned", function()
    fixture(function(f)
        f.package("tam-nut", "0.14.0-1", { "usr/bin/start" })
        T.eq(exists(f.root .. "/usr/bin/start"), false)
        T.eq(f.owned("usr/bin/start", "usr/bin/tam"),
            { "source destination /usr/bin/start is owned by Arch package tam-nut" })
    end)
end)

S.test("install refuses package-owned cultivar links", function()
    fixture(function(f)
        local stage = f.root .. "/stage"
        file(stage .. "/payload/etc/profile.d/tamlinux.sh", "# profile\n")
        local digest = assert(probe("seal", { stage = stage, manifest = {} }).digest)
        for _, path in ipairs({ "usr/bin/tam", "usr/share/doc/tamlinux" }) do
            f.package("conflict-pkg", "1.0-1", { path })
            local r = f.install("install", "--stage", stage, "--digest", digest)
            T.eq(r.code, 1)
            T.contains(r.stderr, "source destination /" .. path .. " is owned by Arch package conflict-pkg")
            P.remove_tree(f.db .. "/conflict-pkg-1.0-1")
        end
    end)
end)

S.test("read-only preview validates retained rollback and Make installation", function()
    fixture(function(f)
        providers(f, nil, true)
        local operator, state = f.root .. "/operator", f.root .. "/var/lib/tamlinux"
        cmd({ "mkdir", "-p", operator .. "/grow" })
        cmd({ "cp", "Makefile", operator .. "/Makefile" })
        cmd({ "cp", "grow/main.lua", operator .. "/grow" })
        cmd({ "cp", "-R", "grow/lua", operator .. "/grow/lua" })
        cmd({ "mkdir", "-p", operator .. "/grow/lua/lib" })
        for _, name in ipairs({ "cli", "json", "posix", "proc", "sha256" }) do
            cmd({ "cp", "tools/lib/" .. name .. ".lua", operator .. "/grow/lua/lib" })
        end
        local plan_file = operator .. "/plan.json"
        local function stage(version, text)
            local path = f.root .. "/stage-" .. version
            local relative = "/payload/etc/profile.d/tamlinux.sh"
            file(path .. relative, text)
            local digest = assert(probe("seal", { stage = path, manifest = {
                version = version, components = {},
            } }).digest)
            local function preview() return f.install("preview", "--stage", path, "--digest", digest) end
            local function keep()
                local target = operator .. "/" .. digest
                assert(os.rename(path, target))
                path = target
                return path .. relative
            end
            return digest, preview, keep
        end
        local digest, preview, keep = stage("0.0.1", "one")
        local first = json.decode(good(preview()))
        T.eq(first.rollback, { kind = "clean" })
        T.eq(exists(state), false)
        local binary = keep()
        local host = cmd({ "uname", "-n" }):gsub("\n+$", "")
        local function plan(name, target)
            P.write(plan_file, json.encode({ host = name, target = target }))
        end
        local function install()
            return P.run({ "/usr/bin/make", "grow-install", "SOURCE_PLAN=" .. plan_file }, { cwd = operator })
        end
        plan("", first)
        T.contains(install().stderr, "host or root identity changed")
        plan(host, first)
        cmd({ "chmod", "755", binary })
        T.contains(install().stderr, "stage files differ")
        cmd({ "chmod", "644", binary })
        f.package("another-owner", "1-1", { "etc/profile.d/tamlinux.sh" })
        T.contains(install().stderr, "is owned by Arch package another-owner")
        local integration = f.root .. "/etc/profile.d/tamlinux.sh"
        T.eq(exists(integration), false)
        P.remove_tree(f.db .. "/another-owner-1-1")
        for _ = 1, 2 do good(install()) end
        local current = { kind = "source", manifest = digest }
        T.eq(json.decode(good(preview())).rollback, current)

        local _, preview_second, keep_second = stage("0.0.2", "two")
        local second = json.decode(good(preview_second()))
        T.eq(second.rollback, current)
        keep_second()
        plan(host, second)
        good(install())
        T.eq(P.read(integration), "two")
        good(f.install("rollback"))
        T.eq(P.read(integration), "one")
        local pending = state .. "/pending.json"
        P.write(pending, "{}")
        T.contains(preview().stderr, "pending installation")
        assert(os.remove(pending))
        cmd({ "chmod", "755", binary })
        T.contains(preview().stderr, "stage files differ")
        cmd({ "chmod", "644", binary })
        P.write(state .. "/integration/" .. digest .. "/etc/profile.d/tamlinux.sh", "changed")
        T.contains(preview().stderr, "retained integration file differs")
        T.eq(exists(pending), false)
    end)
end)

S.test("missing build tools list Arch packages", function()
    local problems = probe("build")
    T.eq(preflight.build_problems({ PATH = "/does-not-exist" }), problems)
    T.contains(problems, "cc (Arch package: gcc)")
    T.contains(problems, "pkg-config (Arch package: pkgconf)")
end)

S.test("package list covers build and native runtime providers", function()
    local info = probe("providers")
    local declared = {}
    for _, spec in ipairs(info.declared) do declared[package_name(spec)] = true end
    for _, list in ipairs({ info.build, info.headers, info.commands, info.files }) do
        for _, spec in pairs(list) do T.ok(declared[package_name(spec)], "undeclared package " .. spec) end
    end
    for _, name in ipairs({
        "hyprland", "hyprland-plugin-hyprbars", "hypridle", "quickshell",
        "python-fonttools", "foot", "efl", "wl-clipboard", "ffmpeg",
        "xdg-terminal-exec", "gum", "ttf-jetbrains-mono-nerd",
    }) do
        T.eq(declared[name], nil)
    end
    for _, name in ipairs({ "adwaita-cursors", "chromium", "ttf-jetbrains-mono",
        "ttf-nerd-fonts-symbols-mono" }) do
        T.ok(declared[name], "missing declared package " .. name)
    end
    T.ok(info.commands.chromium)
end)

S.test("version notes require the requested section and wrap at 72 columns", function()
    local absent = probe("notes", { changelog = "# Changelog\n\n## Unreleased\n\n- stale item\n", version = "0.6.32" })
    T.contains(absent.error, "no '## [0.6.32]' section")
    local notes = probe("notes", { changelog = [[
# Changelog

## [0.6.37]

- real fix with a long bullet description that exceeds seventy-two columns so it wraps cleanly on normal monitors

## Unreleased

- stale
]], version = "0.6.37" }).text
    T.match(notes, "^Tamlinux 0%.6%.37 version notes\n\n%- real fix")
    for line in notes:gmatch("[^\n]+") do T.ok(#line <= 72, line) end
end)

S.test("cultivar rootstocks.json and dependencies.json override fallback and validate rootstock", function()
    T.with_tempdir(function(tmp)
        local repo = tmp .. "/tamlinux"
        local function git(...)
            cmd({ "git", "-C", repo, ... })
        end
        cmd({ "git", "init", "-q", repo })
        git("config", "user.email", "test@example.com")
        git("config", "user.name", "Test")
        file(repo .. "/CULTIVAR", "Northern Torch\n")
        git("add", "CULTIVAR")
        git("commit", "-q", "-m", "old cultivar without json")

        -- Older cultivar commit without JSON falls back cleanly.
        local old_deps = probe("cultivar_deps", { repo = repo })
        T.eq(old_deps.packages, json.null)
        local old_rs = probe("cultivar_rootstock", { repo = repo })
        T.eq(preflight.cultivar_dependencies(repo), nil)
        T.eq(preflight.cultivar_rootstock_problems(repo), old_rs.problems)
        T.eq(#old_rs.problems, 0)
        local old_seeds = probe("cultivar_seeds", { repo = repo })
        T.eq(old_seeds.seeds, json.null)

        -- Add rootstocks.json and dependencies.json and commit.
        file(repo .. "/rootstocks.json", [[
{
  "schema": 1,
  "rootstocks": {
    "arch-systemd": {
      "status": "supported",
      "core_seeds": { "base": ["base", "systemd"] }
    },
    "void-runit": {
      "status": "planned"
    }
  },
  "cultivars": {
    "Northern Torch": {
      "rootstocks": ["arch-systemd"]
    }
  }
}
]])
        file(repo .. "/dependencies.json", [[
{
  "schema": 1,
  "cultivars": {
    "Northern Torch": {
      "rootstocks": {
        "arch-systemd": {
          "groups": {
            "build_tools": ["gcc", "make"],
            "runtime": ["bash", "gcc"]
          }
        }
      }
    }
  }
}
]])
        git("add", "rootstocks.json", "dependencies.json")
        git("commit", "-q", "-m", "add rootstocks and dependencies json")

        local deps = probe("cultivar_deps", { repo = repo })
        T.eq(preflight.cultivar_dependencies(repo), deps.packages)
        T.eq(#deps.packages, 3)
        T.eq(deps.packages[1], "gcc")
        T.eq(deps.packages[2], "make")
        T.eq(deps.packages[3], "bash")

        local ok_rs = probe("cultivar_rootstock", { repo = repo, rootstock = "arch-systemd" })
        T.eq(preflight.cultivar_rootstock_problems(repo), ok_rs.problems)
        T.eq(#ok_rs.problems, 0)

        local bad_rs = probe("cultivar_rootstock", { repo = repo, rootstock = "void-runit" })
        T.eq(preflight.cultivar_rootstock_problems(repo, "HEAD", "void-runit"), bad_rs.problems)
        T.ok(#bad_rs.problems >= 1)
        T.contains(bad_rs.problems[1], "planned")

        local seeds = probe("cultivar_seeds", { repo = repo, rootstock = "arch-systemd" })
        T.eq(#seeds.seeds, 2)
        T.eq(seeds.seeds[1], "base")
        T.eq(seeds.seeds[2], "systemd")
    end)
end)

return S
