local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local fs = require("tam.posix")
local json = require("tam.json")
local sha256 = require("tam.sha256")
local chop = require("tam_grow.chop")
local files = require("tam_grow.files")
local manifest = require("tam_grow.manifest")
local transaction = require("tam_grow.transaction")
local S = T.suite("Grow chop")

local function run(argv, opts)
    local r = P.run(argv, opts)
    T.eq(r.code, 0, r.stderr)
    return r.stdout
end

local function plan_chop(data)
    local options = {}
    for name, value in pairs(data) do options[name] = value end
    options.rootstock_file = fs.abspath("grow/arch-rootstock")
    local ok, result = pcall(chop.plan, data.root, options)
    if ok then return result end
    return { error = tostring(result) }
end

local function apply_chop(data)
    local options = {}
    for name, value in pairs(data) do options[name] = value end
    options.rootstock_file = fs.abspath("grow/arch-rootstock")
    return chop.apply(data.root, options)
end

local function activate(data)
    local ok, result = pcall(function()
        local stage = data.stage
        local manifest_path = stage .. "/manifest.json"
        files.write_json(manifest_path, {
            version = data.version or "0.7.27",
            components = {},
            files = manifest.inventory(stage .. "/payload"),
        })
        local digest = assert(sha256.file(manifest_path))
        local install = transaction.new(data.root)
        install:locked(function()
            install:retain(stage, digest)
            install:start(nil, digest)
        end)
        return { digest = digest }
    end)
    if ok then return result end
    return { error = tostring(result) }
end

local function file(path, data, mode)
    run({ "mkdir", "-p", path:match("^(.*)/[^/]+$") })
    P.write(path, data)
    run({ "chmod", mode or "644", path })
end

local function exists(path)
    return P.run({ "test", "-e", path }).code == 0
end

local function add_pkg(dbpath, name, version, depends, provides)
    local lines = { "%NAME%", name, "", "%VERSION%", version or "1.0-1", "" }
    if depends and #depends > 0 then
        table.insert(lines, "%DEPENDS%")
        for _, d in ipairs(depends) do table.insert(lines, d) end
        table.insert(lines, "")
    end
    if provides and #provides > 0 then
        table.insert(lines, "%PROVIDES%")
        for _, p in ipairs(provides) do table.insert(lines, p) end
        table.insert(lines, "")
    end
    local pkgdir = dbpath .. "/local/" .. name .. "-" .. (version or "1.0-1")
    file(pkgdir .. "/desc", table.concat(lines, "\n") .. "\n")
    file(pkgdir .. "/files", "%FILES%\n")
end

local function fixture_root(dir)
    local root = dir .. "/root"
    local db = root .. "/var/lib/pacman"
    file(db .. "/local/ALPM_DB_VERSION", "9\n")
    -- Core rootstock packages + virtual provide chain
    add_pkg(db, "base", "3-2", { "bash", "coreutils", "filesystem", "glibc", "pacman", "systemd", "sh" })
    add_pkg(db, "bash", "5.2-1", { "glibc" }, { "sh" })
    add_pkg(db, "coreutils", "9.5-1", { "glibc" })
    add_pkg(db, "filesystem", "2024.04-1", {})
    add_pkg(db, "glibc", "2.40-1", { "tzdata" })
    add_pkg(db, "tzdata", "2024b-1", {})
    add_pkg(db, "pacman", "7.0-1", { "glibc", "libarchive" })
    add_pkg(db, "libarchive", "3.7-1", { "glibc" })
    add_pkg(db, "systemd", "256-1", { "glibc", "dbus-units" })
    add_pkg(db, "dbus-broker-units", "36-1", { "glibc" }, { "dbus-units" })
    add_pkg(db, "openssh", "9.9-1", { "glibc" })
    add_pkg(db, "linux", "6.12-1", { "coreutils" })
    -- Desktop / extra packages to be pruned
    add_pkg(db, "chromium", "157.0-1", { "glibc" })
    add_pkg(db, "foot", "1.19-1", { "glibc" })
    add_pkg(db, "wlroots0.20", "0.20.0-1", { "glibc" })
    add_pkg(db, "tmux", "3.5-1", { "glibc" })
    -- tam-bud binaries and docs
    file(root .. "/usr/bin/tam", "#!/bin/sh\n", "755")
    file(root .. "/usr/bin/tam-go", "#!/bin/sh\n", "755")
    file(root .. "/usr/bin/tam-grow", "#!/bin/sh\n", "755")
    file(root .. "/usr/bin/tam-wipe", "#!/bin/sh\n", "755")
    file(root .. "/usr/share/doc/tamlinux/README", "docs\n")
    return root, db
end

S.test("default arch-rootstock transitive closure and dry run", function()
    T.with_tempdir(function(dir)
        local root = fixture_root(dir)
        local plan = plan_chop({ root = root })
        T.eq(plan.error, nil)
        T.eq(plan.installed_count, 16)
        T.eq(plan.keep_count, 12)
        T.eq(plan.remove_count, 4)
        T.eq(plan.remove_packages, { "chromium", "foot", "tmux", "wlroots0.20" })
        -- Dry run must not touch installed packages or /usr/bin/tam
        T.ok(exists(root .. "/var/lib/pacman/local/chromium-157.0-1/desc"))
        T.ok(exists(root .. "/usr/bin/tam"))
    end)
end)

S.test("baseline file and --keep preserve extra packages", function()
    T.with_tempdir(function(dir)
        local root = fixture_root(dir)
        local baseline = dir .. "/baseline.txt"
        P.write(baseline, table.concat({
            "# minimal baseline",
            "base", "bash", "coreutils", "filesystem", "glibc", "tzdata",
            "pacman", "libarchive", "systemd", "dbus-broker-units",
            "openssh", "linux",
        }, "\n") .. "\n")
        local plan = plan_chop({ root = root, baseline = baseline, keep = { "tmux" } })
        T.eq(plan.error, nil)
        T.eq(plan.remove_packages, { "chromium", "foot", "wlroots0.20" })
    end)
end)

S.test("snapshot-db mode reads package names from snapshot pacman db", function()
    T.with_tempdir(function(dir)
        local root = fixture_root(dir)
        local snap_db = dir .. "/snap/var/lib/pacman"
        for _, pkg in ipairs({
            "base", "bash", "coreutils", "filesystem", "glibc", "tzdata",
            "pacman", "libarchive", "systemd", "dbus-broker-units", "openssh", "linux",
        }) do
            add_pkg(snap_db, pkg, "1.0-1", {})
        end
        local plan = plan_chop({ root = root, snapshot_db = snap_db })
        T.eq(plan.error, nil)
        T.eq(plan.remove_packages, { "chromium", "foot", "tmux", "wlroots0.20" })
    end)
end)

S.test("safety floor refuses removing protected core packages or last kernel", function()
    T.with_tempdir(function(dir)
        local root = fixture_root(dir)
        local bad = dir .. "/bad-baseline.txt"
        P.write(bad, "base\nbash\ncoreutils\nfilesystem\nglibc\npacman\nsystemd\n")
        local plan = plan_chop({ root = root, baseline = bad })
        T.contains(plan.error, "protected rootstock packages")
        T.contains(plan.error, "openssh")
        T.contains(plan.error, "linux")
    end)
end)

S.test("apply removes scion and extra packages while keeping tam and user config by default", function()
    T.with_tempdir(function(dir)
        local root = fixture_root(dir)
        local stage = dir .. "/stage"
        local home = dir .. "/home"
        file(stage .. "/payload/usr/lib/tamlinux/current/VERSION", "0.7.27\n")
        file(stage .. "/payload/usr/lib/tamlinux/current/bin/tam", "#!/bin/sh\n", "755")
        file(stage .. "/payload/usr/lib/tamlinux/current/bin/tam-go", "#!/bin/sh\n", "755")
        file(stage .. "/payload/usr/lib/tamlinux/current/bin/tam-grow", "#!/bin/sh\n", "755")
        file(stage .. "/payload/usr/lib/tamlinux/current/bin/tam-wipe", "#!/bin/sh\n", "755")
        file(stage .. "/payload/usr/lib/tamlinux/current/bin/tam-dock", "#!/bin/sh\n", "755")
        local act = activate({ root = root, stage = stage, version = "0.7.27" })
        T.eq(act.error, nil)
        file(home .. "/.config/tamlinux/theme", "dark\n")
        file(home .. "/Documents/keep.txt", "precious\n")

        local result = apply_chop({ root = root, user_home = home })
        T.eq(result.error, nil)
        T.eq(result.applied, true)
        T.eq(result.scion_version, "0.7.27")
        T.eq(result.archive_dir, json.null)
        -- Scion uninstalled and extra packages pruned
        T.ok(not exists(root .. "/var/lib/tamlinux/active.json"))
        T.ok(not exists(root .. "/usr/lib/tamlinux/current/bin/tam-dock"))
        T.ok(not exists(root .. "/var/lib/pacman/local/chromium-157.0-1"))
        T.ok(exists(root .. "/var/lib/pacman/local/openssh-9.9-1/desc"))
        -- /usr/bin/{tam,tam-go,tam-grow,tam-wipe} and user config preserved by default
        T.ok(exists(root .. "/usr/bin/tam"))
        T.ok(exists(root .. "/usr/bin/tam-go"))
        T.ok(exists(root .. "/usr/bin/tam-grow"))
        T.ok(exists(root .. "/usr/bin/tam-wipe"))
        T.ok(exists(home .. "/.config/tamlinux/theme"))
        T.ok(exists(home .. "/Documents/keep.txt"))
    end)
end)

S.test("apply with --self and --archive-user-config removes tam and archives config", function()
    T.with_tempdir(function(dir)
        local root = fixture_root(dir)
        local home = dir .. "/home"
        file(home .. "/.config/tamlinux/theme", "dark\n")
        file(home .. "/.config/xdg-terminals.list", "tamlinux-tam-last.desktop\n")
        file(home .. "/.local/state/tamlinux/marker", "1\n")
        file(home .. "/Documents/keep.txt", "precious\n")

        local result = apply_chop({
            root = root,
            remove_self = true,
            archive_user_config = true,
            user_home = home,
        })
        T.eq(result.error, nil)
        T.ok(not exists(root .. "/usr/bin/tam"))
        T.ok(not exists(root .. "/usr/bin/tam-go"))
        T.ok(not exists(root .. "/usr/bin/tam-grow"))
        T.ok(not exists(root .. "/usr/bin/tam-wipe"))
        T.ok(not exists(root .. "/usr/share/doc/tamlinux"))
        T.ok(not exists(home .. "/.config/tamlinux"))
        T.ok(not exists(home .. "/.config/xdg-terminals.list"))
        T.ok(result.archive_dir ~= nil)
        T.ok(exists(result.archive_dir .. "/.config/tamlinux/theme"))
        T.ok(exists(result.archive_dir .. "/.config/xdg-terminals.list"))
        T.ok(exists(result.archive_dir .. "/.local/state/tamlinux/marker"))
        T.ok(exists(home .. "/Documents/keep.txt"))
    end)
end)

S.test("Grow Lua CLI projects a dry-run chop", function()
    T.with_tempdir(function(dir)
        local root = fixture_root(dir)
        local out = run({ (arg and arg[-1]) or "lua5.5", "-E", "grow/main.lua", "chop", "--root", root, "--json" })
        local plan = json.decode(out)
        T.eq(plan.remove_packages, { "chromium", "foot", "tmux", "wlroots0.20" })
    end)
end)

S.test("Mac connectivity and thermal packages are preserved and protected by safety floor", function()
    T.with_tempdir(function(dir)
        local root, db = fixture_root(dir)
        add_pkg(db, "b43-firmware", "6.30-1", {})
        add_pkg(db, "broadcom-wl-dkms", "6.30-1", { "dkms" })
        add_pkg(db, "dkms", "3.4-1", { "glibc" })
        add_pkg(db, "linux-headers", "6.12-1", { "linux" })
        add_pkg(db, "mbpfan-git", "2.5-1", { "glibc" })
        add_pkg(db, "zram-generator", "1.2-1", { "systemd" })
        local plan = plan_chop({ root = root })
        T.eq(plan.error, nil)
        T.eq(plan.remove_packages, { "chromium", "foot", "tmux", "wlroots0.20" })
        -- A custom baseline that omits installed Broadcom Wi-Fi must be rejected.
        local bad = dir .. "/mac-bad-baseline.txt"
        P.write(bad, "base\nbash\ncoreutils\nfilesystem\nglibc\npacman\nsystemd\nopenssh\nlinux\n")
        local blocked = plan_chop({ root = root, baseline = bad })
        T.contains(blocked.error, "protected rootstock packages")
        T.contains(blocked.error, "b43-firmware")
        T.contains(blocked.error, "broadcom-wl-dkms")
    end)
end)

S.test("default chop preserves lua and share/tamlinux/lua while --self removes them", function()
    T.with_tempdir(function(dir)
        local root, db = fixture_root(dir)
        add_pkg(db, "lua", "5.5.1-1", { "glibc" })
        local stage = dir .. "/stage"
        local home = dir .. "/home"
        file(stage .. "/payload/usr/lib/tamlinux/current/VERSION", "0.8.3\n")
        file(stage .. "/payload/usr/lib/tamlinux/current/bin/tam", "#!/bin/sh\n", "755")
        file(stage .. "/payload/usr/lib/tamlinux/current/lib/tamlinux/grow/main.lua", "-- grow\n")
        file(stage .. "/payload/usr/lib/tamlinux/current/share/tamlinux/lua/tam/posix.lua", "return {}\n")
        file(stage .. "/payload/usr/share/tamlinux/lua/tam/posix.lua", "return {}\n")
        file(stage .. "/payload/usr/lib/lua/5.5/ffi.so", "ffi-so\n", "755")
        file(stage .. "/payload/usr/lib/lua/5.5/bit.so", "bit-so\n", "755")
        local act = activate({ root = root, stage = stage, version = "0.8.3" })
        T.eq(act.error, nil)

        local kept = apply_chop({ root = root, user_home = home })
        T.eq(kept.error, nil)
        T.ok(exists(root .. "/var/lib/pacman/local/lua-5.5.1-1/desc"))
        T.ok(exists(root .. "/usr/bin/tam"))
        T.ok(exists(root .. "/usr/lib/tamlinux/grow/main.lua"))
        T.ok(exists(root .. "/usr/lib/tamlinux/grow/lua/tam/posix.lua"))
        T.ok(exists(root .. "/usr/lib/tamlinux/grow/lua/ffi.so"))
        T.ok(exists(root .. "/usr/lib/tamlinux/grow/lua/bit.so"))
        T.ok(not exists(root .. "/usr/share/tamlinux/lua/tam/posix.lua"))
        T.ok(not exists(root .. "/usr/lib/lua/5.5/ffi.so"))
        T.ok(not exists(root .. "/usr/lib/lua/5.5/bit.so"))
        -- Re-activating a scion after chop must succeed without colliding on /usr/share/tamlinux/lua or /usr/lib/lua/5.5.
        local react = activate({ root = root, stage = stage, version = "0.8.3" })
        T.eq(react.error, nil)
        T.ok(exists(root .. "/usr/lib/lua/5.5/ffi.so"))
        T.ok(exists(root .. "/usr/lib/lua/5.5/bit.so"))

        local stripped = apply_chop({ root = root, remove_self = true, user_home = home })
        T.eq(stripped.error, nil)
        T.ok(not exists(root .. "/var/lib/pacman/local/lua-5.5.1-1"))
        T.ok(not exists(root .. "/usr/lib/tamlinux/grow"))
        T.ok(not exists(root .. "/usr/share/tamlinux/lua"))
        T.ok(not exists(root .. "/usr/lib/lua/5.5/ffi.so"))
        T.ok(not exists(root .. "/usr/lib/lua/5.5/bit.so"))
    end)
end)

return S
