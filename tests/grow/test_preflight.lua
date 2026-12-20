local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local json = require("tam.json")
local sha256 = require("tam.sha256")
local build = require("tam_grow.build")
local chop = require("tam_grow.chop")
local files = require("tam_grow.files")
local manifest = require("tam_grow.manifest")
local preflight = require("tam_grow.preflight")
local S = T.suite("Grow preflight")

local function good(r)
    T.eq(r.code, 0, r.stderr)
    return r.stdout
end
local function cmd(argv, opts) return good(P.run(argv, opts)) end
local function file(path, text, mode)
    cmd({ "mkdir", "-p", path:match("^(.*)/[^/]+$") })
    P.write(path, text)
    cmd({ "chmod", mode or "644", path })
end
local function exists(path) return P.run({ "test", "-e", path }).code == 0 end
local function package_name(spec) return spec:match("^([^>=]+)") end

local function seal(stage, data)
    local receipt = {}
    for k, v in pairs(data) do receipt[k] = v end
    receipt.files = manifest.inventory(stage .. "/payload")
    local path = stage .. "/manifest.json"
    files.write_json(path, receipt)
    return assert(sha256.file(path))
end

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
        function f.runtime()
            return preflight.runtime_problems(root)
        end
        function f.owned(...)
            local ok, result = pcall(preflight.ownership_problems, root, { ... })
            if ok then return result end
            return { error = tostring(result) }
        end
        function f.install(action, ...)
            return P.run({ (arg and arg[-1]) or "lua", "-E", "grow/main.lua", "transaction", action, "--root", root, ... })
        end
        fn(f)
    end)
end

S.test("only the clean Chromium profile replaces the GTK portal requirement", function()
    fixture(function(f)
        local packages = { "chromium", "xdg-desktop-portal-gtk" }
        T.eq(preflight.missing_pacman_packages(f.root, nil, packages), packages)
        file(f.root .. "/usr/share/chromium-tamlinux/profile", "native\n")
        T.eq(preflight.missing_pacman_packages(f.root, nil, packages), { "chromium-tamlinux" })
        f.package("chromium-tamlinux", "1-1")
        T.eq(preflight.missing_pacman_packages(f.root, nil, packages), {})
        T.not_contains(f.runtime(), "missing Arch package dependency: xdg-desktop-portal-gtk")
    end)
end)

S.test("Void bootstrap stops before the Arch install path", function()
    T.with_tempdir(function(root)
        local release = root .. "/usr/lib/os-release"
        file(release, 'ID="void"\r\nPRETTY_NAME="Void Linux"\r\n')
        T.eq(preflight.detect_rootstock(root), "void-runit")
        T.eq(preflight.runtime_problems(root), { preflight.void_runtime_problem })
        for _, action in ipairs({ "preflight", "deps", "guide" }) do
            local result = P.run({ (arg and arg[-1]) or "lua", "-E", "grow/main.lua", action, "--root", root })
            T.eq(result.code, 1, result.stdout .. result.stderr)
            T.contains(result.stderr, preflight.void_runtime_problem)
            T.not_contains(result.stdout .. result.stderr, "pacman -S")
            T.not_contains(result.stdout, "Arch packages:")
            T.not_contains(result.stdout, "Proceed with Tamlinux installation?")
        end
    end)
end)

S.test("Alpine uses the target apk records and checks OpenRC before installation", function()
    T.with_tempdir(function(root)
        file(root .. "/usr/lib/os-release", 'ID="alpine"\n')
        file(root .. "/lib/apk/db/installed", "P:busybox\nF:usr/bin\nR:foo\n\nP:dbus\n")
        T.eq(preflight.detect_rootstock(root), "alpine-openrc")
        T.eq(preflight.missing_apk_packages(root, { "dbus", "elogind", "busybox" }), { "elogind" })
        T.eq(preflight.ownership_problems(root, { "usr/bin/foo", "usr/bin/bar" }),
            { "source destination /usr/bin/foo is owned by apk package busybox" })
        T.contains(table.concat(preflight.openrc_problems(root), " "), "/etc/init.d/elogind")
        local function login() return table.concat(preflight.openrc_problems(root), " "):find("util-linux-login", 1, true) end
        file(root .. "/bin/busybox", "", "755")
        T.eq(P.run({ "ln", "-s", "busybox", root .. "/bin/login" }).code, 0)
        T.ok(login())
        T.eq(P.run({ "rm", root .. "/bin/login" }).code, 0)
        file(root .. "/bin/login", "", "755")
        T.ok(not login())
        T.eq(preflight.lua_command(root), "/usr/bin/lua5.5")
        T.eq(#preflight.openrc_service_commands(root), 4)
        file(root .. "/etc/runlevels/sysinit/udev", "")
        file(root .. "/etc/runlevels/default/dbus", "")
        T.eq(preflight.openrc_service_commands(root), {
            "rc-update add elogind default && rc-service elogind start",
            "rc-update add polkit default && rc-service polkit start",
        })
        local wpa = "rc-update add wpa_supplicant default && rc-service wpa_supplicant start"
        local manager = "rc-update add networkmanager default && rc-service networkmanager start"
        T.eq(preflight.openrc_network_commands(root), { wpa, manager })
        local interfaces = root .. "/etc/network/interfaces"
        file(interfaces, "auto lo\niface lo inet loopback\n")
        T.eq(preflight.openrc_network_commands(root), { wpa, manager })
        file(interfaces, "# wired\nauto lo\niface lo inet loopback\n\nauto eth0\niface eth0 inet dhcp\n")
        T.eq(preflight.openrc_network_commands(root), {
            wpa, "cp /etc/network/interfaces /etc/network/interfaces.before-networkmanager",
            "ifdown eth0; printf 'auto lo\\niface lo inet loopback\\n' >/etc/network/interfaces; " .. manager,
        })
        file(interfaces, "auto eth0\niface eth0 inet static\n    address 10.0.0.2/24\n")
        T.eq(preflight.openrc_network_commands(root), nil)
        file(interfaces, "auto eth0\niface eth0 inet dhcp\n    hostname lab\n")
        T.eq(preflight.openrc_network_commands(root), nil)
        file(root .. "/etc/runlevels/default/networkmanager", "")
        T.eq(preflight.openrc_network_commands(root), {})
        for _, action in ipairs({ "chop", "pack-media" }) do
            local r = P.run({ arg[-1] or "lua", "-E", "grow/main.lua", action, "--root", root })
            T.eq(r.code, 1, r.stdout .. r.stderr)
            T.contains(r.stderr, preflight.alpine_pending)
            T.not_contains(r.stdout, "Arch packages:")
        end
    end)
end)

local function providers(f, skip, include_minimum)
    local packages, paths = {}, {}
    for _, entry in ipairs(preflight.runtime_commands) do
        local name, spec = entry[1], entry[2]
        if name ~= skip then packages[spec], paths["usr/bin/" .. name] = true, "755" end
    end
    for _, entry in ipairs(preflight.runtime_files) do
        packages[entry[2]], paths[entry[1]] = true, "644"
    end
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
        T.not_contains(preflight.missing_pacman_packages(f.root, "grow/arch-packages"), "wl-clipboard")
    end)
end)

S.test("tam-pane stages carry their own runtime requirements", function()
    fixture(function(f)
        providers(f)
        local stage = f.root .. "/stage"
        file(stage .. "/payload/etc/profile.d/tamlinux.sh", "# profile\n")
        local receipt = { version = "0.7.27", components = { ["tam-pane"] = "locked" } }
        local function preview()
            local digest = seal(stage, receipt)
            return f.install("preview", "--stage", stage, "--digest", digest)
        end
        receipt.native_pane = true
        good(preview())
        assert(os.remove(f.root .. "/usr/lib/libgbm.so.1"))
        T.contains(preview().stderr, "libgbm.so.1")
        file(f.root .. "/usr/lib/libgbm.so.1", "")
        good(preview())
    end)
end)

S.test("tam-pane package transition preserves other clients", function()
    local current = preflight.declared_packages("grow/arch-packages")
    T.not_contains(current, "wlroots0.20")
    for _, name in ipairs({ "mesa", "libglvnd", "libinput",
        "wayland" }) do
        T.contains(current, name)
    end
end)

S.test("staged clipboard programs must be executable", function()
    fixture(function()
        local path = manifest.payload_current .. "/bin/"
        local receipt = { components = { ["tam-twig"] = "commit" }, files = {} }
        for _, name in ipairs({ "tam-copy", "tam-paste", "wl-copy", "wl-paste" }) do
            receipt.files[path .. name] = { 493, "hash" }
        end
        T.eq(manifest.clipboard_problems(receipt), {})
        receipt.files[path .. "tam-paste"][1] = 420
        T.eq(manifest.clipboard_problems(receipt), { "tam-twig did not stage an executable tam-paste" })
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
        local declared = preflight.declared_packages("grow/arch-packages")
        local localbin = f.root .. "/home/user/.local/bin"
        for _, tool in ipairs({ "jq", "grim" }) do
            T.contains(declared, tool)
            file(localbin .. "/" .. tool, "", "755")
            local path = "usr/bin/" .. tool
            local package = "missing Arch package dependency: " .. tool
            local native = "missing native executable /" .. path .. " (Arch package: " .. tool .. ")"
            local problems = f.runtime()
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
        T.contains(f.runtime(), "missing native executable /usr/bin/jq (Arch package: jq)")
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
        local digest = seal(stage, { version = "0.8.0" })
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
        cmd({ "mkdir", "-p", operator .. "/grow/lua/tam" })
        for _, name in ipairs({ "cli", "json", "posix", "proc", "sha256" }) do
            cmd({ "cp", "../libtam/lua/tam/" .. name .. ".lua", operator .. "/grow/lua/tam" })
        end
        local plan_file = operator .. "/plan.json"
        local function stage(version, text)
            local path = f.root .. "/stage-" .. version
            local relative = "/payload/etc/profile.d/tamlinux.sh"
            file(path .. relative, text)
            local digest = seal(path, { version = version, components = {} })
            local function preview() return f.install("preview", "--stage", path, "--digest", digest) end
            local function keep()
                local target = operator .. "/" .. digest
                assert(os.rename(path, target))
                path = target
                return path .. relative
            end
            return digest, preview, keep
        end
        local digest, preview, keep = stage("0.8.1", "one")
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
        good(f.install("rollback"))
        T.eq(exists(integration), false)
        T.eq(json.decode(good(preview())).rollback, { kind = "clean" })
        good(install())
        T.eq(P.read(integration), "one")

        local _, preview_second, keep_second = stage("0.8.2", "two")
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
    local problems = preflight.build_problems({ PATH = "/does-not-exist" })
    T.contains(problems, "cc (Arch package: gcc)")
    T.contains(problems, "pkg-config (Arch package: pkgconf)")
end)

S.test("package list covers build and native runtime providers", function()
    local declared = {}
    for _, spec in ipairs(preflight.declared_packages("grow/arch-packages")) do
        declared[package_name(spec)] = true
    end
    for _, entry in ipairs(preflight.build_commands) do
        T.ok(declared[package_name(entry[2])], "undeclared package " .. entry[2])
    end
    for _, entry in ipairs(preflight.build_headers) do
        T.ok(declared[package_name(entry[3])], "undeclared package " .. entry[3])
    end
    local has_chromium = false
    for _, entry in ipairs(preflight.runtime_commands) do
        T.ok(declared[package_name(entry[2])], "undeclared package " .. entry[2])
        if entry[1] == "chromium" then has_chromium = true end
    end
    for _, entry in ipairs(preflight.runtime_files) do
        T.ok(declared[package_name(entry[2])], "undeclared package " .. entry[2])
    end
    for _, name in ipairs({
        "hyprland", "hyprland-plugin-hyprbars", "hypridle", "quickshell",
        "python", "python-fonttools", "foot", "efl", "wl-clipboard", "ffmpeg",
        "xdg-terminal-exec", "gum", "ttf-jetbrains-mono-nerd",
    }) do
        T.eq(declared[name], nil)
    end
    for _, name in ipairs({ "adwaita-cursors", "chromium", "ttf-jetbrains-mono",
        "ttf-nerd-fonts-symbols-mono" }) do
        T.ok(declared[name], "missing declared package " .. name)
    end
    T.ok(has_chromium)
end)

S.test("version notes require the requested section and wrap at 72 columns", function()
    local ok, err = pcall(build.render_version_notes, "# Changelog\n\n## Unreleased\n\n- stale item\n", "0.6.32")
    T.eq(ok, false)
    T.contains(tostring(err), "no '## [0.6.32]' section")
    local notes = build.render_version_notes([[
# Changelog

## [0.6.37]

- real fix with a long bullet description that exceeds seventy-two columns so it wraps cleanly on normal monitors

## Unreleased

- stale
]], "0.6.37")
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
        T.eq(preflight.cultivar_dependencies(repo), nil)
        T.eq(preflight.cultivar_rootstock_problems(repo), {})
        T.eq(chop.cultivar_rootstock_seeds(repo), nil)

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

        local deps = preflight.cultivar_dependencies(repo)
        T.eq(deps, { "gcc", "make", "bash" })

        T.eq(preflight.cultivar_rootstock_problems(repo), {})

        local bad_rs = preflight.cultivar_rootstock_problems(repo, "HEAD", "void-runit")
        T.ok(#bad_rs >= 1)
        T.contains(bad_rs[1], "planned")

        local seeds = chop.cultivar_rootstock_seeds(repo, "HEAD", "arch-systemd")
        T.eq(seeds, { "base", "systemd" })
    end)
end)

S.test("hardware diagnostics detect MacBookPro11,3 dual-GPU, BCM4360, nouveau atomic, applesmc, and hid_apple", function()
    T.with_tempdir(function(tmp)
        local sys = tmp .. "/sysfs"
        file(sys .. "/sys/class/dmi/id/sys_vendor", "Apple Inc.\n")
        file(sys .. "/sys/class/dmi/id/product_name", "MacBookPro11,3\n")
        file(sys .. "/sys/block/sda/removable", "0\n")
        cmd({ "mkdir", "-p", sys .. "/sys/class/net/lo" })
        file(sys .. "/sys/class/drm/card0/driver", "nouveau\n")
        file(sys .. "/sys/class/drm/card0-eDP-1/status", "connected\n")
        file(sys .. "/sys/class/drm/card1/driver", "i915\n")
        file(sys .. "/sys/class/drm/card1-eDP-2/status", "disconnected\n")
        file(sys .. "/sys/module/nouveau/parameters/atomic", "0\n")
        file(sys .. "/sys/module/hid_apple/parameters/fnmode", "2\n")
        file(sys .. "/sys/class/hwmon/hwmon1/name", "applesmc\n")
        file(sys .. "/sys/bus/pci/devices/0000:03:00.0/vendor", "0x14e4\n")
        file(sys .. "/sys/bus/pci/devices/0000:03:00.0/device", "0x43a0\n")
        file(sys .. "/proc/meminfo", "MemTotal: 16384000 kB\nSwapTotal: 0 kB\n")

        local diag = preflight.hardware_diagnostics({ sysfs_root = sys })
        local text = preflight.format_hardware_diagnostics(diag)
        T.ok(diag.is_apple)
        T.eq(#diag.gpus, 2)
        T.contains(text, "broadcom-wl-dkms")
        T.contains(text, "Dual-GPU system detected")
        T.contains(text, "nouveau atomic modesetting is disabled")
        T.contains(text, "Apple SMC detected without mbpfan")
        T.contains(text, "hid_apple loaded (fnmode=2)")
    end)
end)

S.test("hardware diagnostics detect MacBook5,1 low memory, USB-only storage, forcedeth, BCM4322, and GeForce 9400M", function()
    T.with_tempdir(function(tmp)
        local sys = tmp .. "/sysfs"
        file(sys .. "/sys/class/dmi/id/product_name", "MacBook5,1\n")
        file(sys .. "/sys/block/sdb/removable", "1\n")
        file(sys .. "/sys/class/net/enp0s10/driver", "forcedeth\n")
        file(sys .. "/sys/bus/pci/devices/0000:02:00.0/vendor", "0x10de\n")
        file(sys .. "/sys/bus/pci/devices/0000:02:00.0/device", "0x0863\n")
        file(sys .. "/sys/bus/pci/devices/0000:03:00.0/vendor", "0x14e4\n")
        file(sys .. "/sys/bus/pci/devices/0000:03:00.0/device", "0x432b\n")
        file(sys .. "/proc/meminfo", "MemTotal: 2048000 kB\nSwapTotal: 0 kB\n")

        local diag = preflight.hardware_diagnostics({ sysfs_root = sys })
        local text = preflight.format_hardware_diagnostics(diag)
        T.contains(text, "Only removable storage detected")
        T.contains(text, "forcedeth.msi=0 forcedeth.msix=0")
        T.contains(text, "b43-fwcutter and b43-firmware")
        T.contains(text, "Low memory detected")
        T.contains(text, "GeForce 9400M")
    end)
end)

S.test("hardware diagnostics warn when nouveau atomic parameter is unreadable without root (B9)", function()
    T.with_tempdir(function(tmp)
        local sys = tmp .. "/sysfs"
        file(sys .. "/sys/class/drm/card0/driver", "nouveau\n")
        local atomic_path = sys .. "/sys/module/nouveau/parameters/atomic"
        file(atomic_path, "0\n")
        cmd({ "chmod", "000", atomic_path })

        local ok_run, err = pcall(function()
            local fh = io.open(atomic_path, "r")
            if fh then
                fh:close()
                -- Running as root bypasses chmod 000; remove file so fallback still runs.
                os.remove(atomic_path)
            end

            -- 1. Unreadable with no cmdline or modprobe.d
            local diag1 = preflight.hardware_diagnostics({ sysfs_root = sys })
            local text1 = preflight.format_hardware_diagnostics(diag1)
            T.ok(diag1.has_nouveau)
            T.eq(diag1.nouveau_atomic, nil)
            T.eq(diag1.nouveau_atomic_requested, nil)
            T.contains(text1, "[warn] nouveau_atomic:")
            T.contains(text1, "could not be read without root")

            -- 2. Unreadable with /usr/lib/modprobe.d requesting atomic=1
            file(sys .. "/usr/lib/modprobe.d/50-tamlinux-nouveau.conf", "options nouveau atomic=1\n")
            local diag2 = preflight.hardware_diagnostics({ sysfs_root = sys })
            local text2 = preflight.format_hardware_diagnostics(diag2)
            T.eq(diag2.nouveau_atomic_requested, 1)
            T.eq(diag2.nouveau_atomic_source, "modprobe.d")
            T.contains(text2, "[warn] nouveau_atomic:")
            T.contains(text2, "modprobe.d requests atomic=1")
            T.contains(text2, "initramfs")

            -- 3. /etc/modprobe.d overrides same basename to atomic=0
            file(sys .. "/etc/modprobe.d/50-tamlinux-nouveau.conf", "options nouveau atomic=0\n")
            local diag3 = preflight.hardware_diagnostics({ sysfs_root = sys })
            local text3 = preflight.format_hardware_diagnostics(diag3)
            T.eq(diag3.nouveau_atomic_requested, 0)
            T.eq(diag3.nouveau_atomic_source, "modprobe.d")
            T.contains(text3, "[warn] nouveau_atomic:")
            T.contains(text3, "requested off")

            -- 4. /proc/cmdline nouveau.atomic=1 overrides modprobe.d
            file(sys .. "/proc/cmdline", "root=/dev/sda2 nouveau.atomic=1 quiet\n")
            local diag4 = preflight.hardware_diagnostics({ sysfs_root = sys })
            local text4 = preflight.format_hardware_diagnostics(diag4)
            T.eq(diag4.nouveau_atomic_requested, 1)
            T.eq(diag4.nouveau_atomic_source, "cmdline")
            T.contains(text4, "[info] nouveau_atomic:")
            T.contains(text4, "/proc/cmdline")
        end)

        if exists(atomic_path) then
            cmd({ "chmod", "600", atomic_path })
        end
        if not ok_run then error(err) end
    end)
end)

return S
