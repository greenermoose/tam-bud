local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;"
    .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local fs = require("tam.posix")
local json = require("tam.json")
local guide = require("tam_grow.guide")
local sources = require("tam_grow.sources")
local source = require("tam_rootstock.source")
local S = T.suite("Grow guided installation")

-- Run work as if this computer had every distribution's repository file.
local function with_site_words(work)
    local real = source.site_from
    source.site_from = function(stock, base) return real(stock, base, function() return true end) end
    local ok, reason = pcall(work)
    source.site_from = real
    assert(ok, reason)
end

local function make_io(lines)
    local idx = 0
    local out = {}
    local io_in = {
        read = function()
            idx = idx + 1
            return lines[idx]
        end,
    }
    local io_out = {
        write = function(_, ...)
            for i = 1, select("#", ...) do
                out[#out + 1] = tostring(select(i, ...))
            end
        end,
        flush = function() end,
        text = function()
            return table.concat(out)
        end,
    }
    return io_in, io_out
end

local function write_file(path, content)
    assert(fs.makedirs(fs.dirname(path)))
    P.write(path, content)
end

local function make_mac_sysfs(root)
    local sys = root .. "/sysfs"
    write_file(sys .. "/sys/class/dmi/id/sys_vendor", "Apple Inc.\n")
    write_file(sys .. "/sys/class/dmi/id/product_name", "MacBookPro9,2\n")
    write_file(sys .. "/sys/block/sda/size", "976773168\n")
    write_file(sys .. "/sys/block/sda/device/model", "APPLE HDD TOSHIBA\n")
    write_file(sys .. "/sys/block/sda/removable", "0\n")
    write_file(sys .. "/sys/block/sda/queue/rotational", "1\n")
    write_file(sys .. "/sys/class/net/enp1s0f0/operstate", "up\n")
    write_file(sys .. "/sys/class/net/enp1s0f0/driver", "tg3\n")
    assert(fs.makedirs(sys .. "/sys/class/net/wlp2s0b1/wireless"))
    write_file(sys .. "/sys/class/net/wlp2s0b1/operstate", "down\n")
    write_file(sys .. "/sys/class/net/wlp2s0b1/driver", "b43\n")
    write_file(sys .. "/sys/class/hwmon/hwmon2/name", "applesmc\n")
    assert(fs.makedirs(sys .. "/sys/class/backlight/intel_backlight"))
    assert(fs.makedirs(sys .. "/sys/class/leds/smc::kbd_backlight"))
    write_file(sys .. "/sys/bus/pci/devices/0000:02:00.0/vendor", "0x14e4\n")
    write_file(sys .. "/sys/bus/pci/devices/0000:02:00.0/device", "0x4331\n")
    return sys
end

S.test("hardware and Apple MacBookPro9,2 probes format clearly", function()
    T.with_tempdir(function(tmp)
        local sys = make_mac_sysfs(tmp)
        local target_root = tmp .. "/root"
        write_file(target_root .. "/usr/lib/os-release", 'ID=arch\nPRETTY_NAME="Arch Linux"\n')

        local report = guide.probe_system({
            root = target_root,
            sysfs_root = sys,
            look_report = {
                system = { vendor = "Apple Inc.", product = "MacBookPro9,2" },
                cpu = { brand = "Intel(R) Core(TM) i5-3210M" },
                os = { machine = "x86_64" },
            },
            build_problems = {},
            runtime_problems = {},
            missing_packages = { "mesa", "chromium" },
        })

        local text = guide.format_probes(report)
        T.contains(text, "Apple Inc. MacBookPro9,2 (x86_64)")
        T.contains(text, "Intel(R) Core(TM) i5-3210M")
        T.contains(text, "/dev/sda")
        T.contains(text, "enp1s0f0 (ethernet, driver: tg3, state: up)")
        T.contains(text, "wlp2s0b1 (wifi, driver: b43, state: down)")
        T.contains(text, "mbpfan")
        T.contains(text, "BCM4331")
        T.contains(text, "intel_backlight")
        T.contains(text, "smc::kbd_backlight")
        T.contains(text, "2 missing (mesa chromium)")
    end)
end)

S.test("nullable DMI fields use the system vendor and sysfs fallback", function()
    T.with_tempdir(function(tmp)
        local sys = tmp .. "/sysfs"
        write_file(sys .. "/sys/class/dmi/id/product_name", "Standard PC\n")
        local report = guide.probe_system({
            root = tmp .. "/root", sysfs_root = sys, container = false,
            look_report = { hardware = { architecture = "x86_64",
                dmi = { sys_vendor = "QEMU", board_vendor = json.null,
                    product_name = json.null } } },
            build_problems = {}, runtime_problems = {}, missing_packages = {},
        })
        T.contains(guide.format_probes(report), "QEMU Standard PC (x86_64)")
    end)
end)

S.test("cancellation at confirmation leaves target root untouched", function()
    T.with_tempdir(function(tmp)
        local sys = make_mac_sysfs(tmp)
        local target_root = tmp .. "/root"
        write_file(target_root .. "/usr/lib/os-release", 'ID=arch\nPRETTY_NAME="Arch Linux"\n')

        local called = false
        local io_in, io_out = make_io({ "1", "n" })
        local res = guide.run({
            root = target_root,
            sysfs_root = sys,
            look_report = {
                system = { vendor = "Apple Inc.", product = "MacBookPro9,2" },
                cpu = { brand = "Intel Core i5" },
                os = { machine = "x86_64" },
            },
            build_problems = {},
            runtime_problems = {},
            missing_packages = {},
            probe_local = function() return true, "ssh tunnel active" end,
            probe_media = function() return false, "no media" end,
            probe_internet = function() return true, "enp1s0f0 up" end,
            hooks = {
                fetch = function() called = true end,
                deps = function() called = true end,
                build = function() called = true end,
                apply = function() called = true end,
                verify = function() called = true end,
            },
            io_in = io_in,
            io_out = io_out,
        })

        T.eq(res.cancelled, true)
        T.eq(called, false)
        T.contains(io_out.text(), "Proposed Installation Plan")
        T.contains(io_out.text(), "Installation cancelled. No changes were made to the system.")
        T.eq(fs.exists(target_root .. "/usr/lib/tamlinux"), false)
    end)
end)

S.test("cancellation on EOF leaves target root untouched", function()
    T.with_tempdir(function(tmp)
        local target_root = tmp .. "/root"
        write_file(target_root .. "/usr/lib/os-release", 'ID=arch\nPRETTY_NAME="Arch Linux"\n')

        local io_in, io_out = make_io({})
        local res = guide.run({
            root = target_root,
            sysfs_root = tmp .. "/empty-sysfs",
            source = "internet",
            look_report = {
                system = { vendor = "Generic", product = "PC" },
                cpu = { brand = "x86_64 CPU" },
                os = { machine = "x86_64" },
            },
            build_problems = {},
            runtime_problems = {},
            missing_packages = {},
            probe_local = function() return false, "off" end,
            probe_media = function() return false, "off" end,
            probe_internet = function() return true, "up" end,
            io_in = io_in,
            io_out = io_out,
        })

        T.eq(res.cancelled, true)
        T.contains(io_out.text(), "Installation cancelled. No changes were made to the system.")
    end)
end)

S.test("confirmed growth shows numbered progress and verification without Volume 1", function()
    T.with_tempdir(function(tmp)
        local target_root = tmp .. "/root"
        write_file(target_root .. "/usr/lib/os-release", 'ID=arch\nPRETTY_NAME="Arch Linux"\n')

        local order = {}
        local io_in, io_out = make_io({ "y" })
        local res = guide.run({
            root = target_root,
            sysfs_root = tmp .. "/empty-sysfs",
            source = "local",
            essential_only = true,
            look_report = {
                system = { vendor = "Apple Inc.", product = "MacBookPro9,2" },
                cpu = { brand = "Intel Core i5" },
                os = { machine = "x86_64" },
            },
            build_problems = {},
            runtime_problems = {},
            missing_packages = {},
            probe_local = function() return true, "ssh tunnel active" end,
            probe_media = function() return false, "off" end,
            probe_internet = function() return false, "off" end,
            hooks = {
                fetch = function(plan)
                    order[#order + 1] = "fetch:" .. plan.source
                end,
                deps = function()
                    order[#order + 1] = "deps"
                end,
                build = function(plan)
                    T.eq(plan.essential_only, true)
                    order[#order + 1] = "build:essential"
                end,
                apply = function()
                    order[#order + 1] = "apply"
                end,
                verify = function()
                    order[#order + 1] = "verify"
                end,
            },
            io_in = io_in,
            io_out = io_out,
        })

        T.eq(res.cancelled, false)
        T.eq(res.installed, true)
        T.eq(table.concat(order, ","), "fetch:local,deps,build:essential,apply,verify")
        local text = io_out.text()
        T.contains(text, "Volume 0 (essential only, without Volume 1)")
        T.contains(text, "[1/5] Fetch and verify pinned sources")
        T.contains(text, "[5/5] Verify installed Tamlinux scion")
        T.contains(text, "Tamlinux installation complete and verified")
    end)
end)

S.test("failure mid-install stops with step-specific recovery instructions", function()
    T.with_tempdir(function(tmp)
        local target_root = tmp .. "/root"
        write_file(target_root .. "/usr/lib/os-release", 'ID=arch\nPRETTY_NAME="Arch Linux"\n')

        local io_in, io_out = make_io({ "yes" })
        local ok, err = pcall(guide.run, {
            root = target_root,
            sysfs_root = tmp .. "/empty-sysfs",
            source = "media",
            media = "/mnt/tam-media",
            look_report = {
                system = { vendor = "Apple Inc.", product = "MacBookPro9,2" },
                cpu = { brand = "Intel Core i5" },
                os = { machine = "x86_64" },
            },
            build_problems = {},
            runtime_problems = {},
            missing_packages = {},
            probe_local = function() return false, "off" end,
            probe_media = function() return true, "mounted at /mnt/tam-media", "/mnt/tam-media" end,
            probe_internet = function() return false, "off" end,
            hooks = {
                fetch = function() end,
                deps = function() end,
                build = function() error("simulated compiler error", 0) end,
                apply = function() error("must not reach apply", 0) end,
                verify = function() error("must not reach verify", 0) end,
            },
            io_in = io_in,
            io_out = io_out,
        })

        T.eq(ok, false)
        T.contains(tostring(err), "step [3/5]: Build and stage Tamlinux cultivar")
        T.contains(tostring(err), "simulated compiler error")
        T.contains(tostring(err), "Recovery instructions:")
        T.contains(tostring(err), "the live system is untouched")
    end)
end)

S.test("guided probes surface dual-GPU and nouveau diagnostics on MacBookPro11,3", function()
    T.with_tempdir(function(tmp)
        local sys = tmp .. "/sysfs"
        write_file(sys .. "/sys/class/dmi/id/sys_vendor", "Apple Inc.\n")
        write_file(sys .. "/sys/class/dmi/id/product_name", "MacBookPro11,3\n")
        write_file(sys .. "/sys/block/sda/size", "976773168\n")
        write_file(sys .. "/sys/block/sda/removable", "0\n")
        write_file(sys .. "/sys/class/drm/card0/driver", "nouveau\n")
        write_file(sys .. "/sys/class/drm/card0-eDP-1/status", "connected\n")
        write_file(sys .. "/sys/class/drm/card1/driver", "i915\n")
        write_file(sys .. "/sys/class/drm/card1-eDP-2/status", "disconnected\n")
        write_file(sys .. "/sys/module/nouveau/parameters/atomic", "0\n")
        local target_root = tmp .. "/root"
        write_file(target_root .. "/usr/lib/os-release", 'ID=arch\nPRETTY_NAME="Arch Linux"\n')

        local report = guide.probe_system({
            root = target_root,
            sysfs_root = sys,
            look_report = {
                system = { vendor = "Apple Inc.", product = "MacBookPro11,3" },
                cpu = { brand = "Intel Core i7-4850HQ" },
                os = { machine = "x86_64" },
            },
            build_problems = {},
            runtime_problems = {},
            missing_packages = {},
        })

        local text = guide.format_probes(report)
        T.contains(text, "Hardware diagnostics:")
        T.contains(text, "Dual-GPU system detected")
        T.contains(text, "nouveau atomic modesetting is disabled")
    end)
end)

S.test("root without --build-user stops before step 1 and explains the choice", function()
    T.with_tempdir(function(tmp)
        local target_root = tmp .. "/root"
        write_file(target_root .. "/usr/lib/os-release", 'ID=arch\nPRETTY_NAME="Arch Linux"\n')
        local step1_ran = false
        local io_in, io_out = make_io({ "y" })
        local ok, err = pcall(guide.run, {
            root = target_root,
            repos = tmp .. "/repos",
            work = tmp .. "/work",
            sysfs_root = tmp .. "/empty-sysfs",
            source = "internet",
            euid = 0,
            look_report = { system = { vendor = "PC", product = "Box" }, cpu = { brand = "x86_64" }, os = { machine = "x86_64" } },
            build_problems = {},
            runtime_problems = {},
            missing_packages = {},
            probe_local = function() return false, "off" end,
            probe_media = function() return false, "off" end,
            probe_internet = function() return true, "up" end,
            hooks = {
                fetch = function() step1_ran = true end,
            },
            io_in = io_in,
            io_out = io_out,
        })
        T.eq(ok, false)
        T.eq(step1_ran, false)
        T.contains(tostring(err), "--build-user")
        T.contains(tostring(err), "BUILD_USER")
        T.contains(tostring(err), "pkexec")
    end)
end)

S.test("--build-user rejects non-root, unknown user, root, and unwritable directories", function()
    T.with_tempdir(function(tmp)
        local repos = tmp .. "/repos"
        local work = tmp .. "/work"
        assert(fs.makedirs(repos))
        assert(fs.makedirs(work))

        local function base_plan(user_name)
            return {
                repos = repos,
                work = work,
                root = "/",
                build_user = user_name,
            }
        end

        -- Non-root caller passing --build-user
        local ok, err = pcall(guide.validate_build_user, base_plan("builder"), { euid = 1000 })
        T.eq(ok, false)
        T.contains(tostring(err), "as root")

        -- Unknown user
        ok, err = pcall(guide.validate_build_user, base_plan("ghost"), {
            euid = 0,
            lookup_user = function() return nil end,
        })
        T.eq(ok, false)
        T.contains(tostring(err), "unknown build user")

        -- Root by name
        ok, err = pcall(guide.validate_build_user, base_plan("root"), {
            euid = 0,
            lookup_user = function() return { name = "root", uid = 0, gid = 0, home = "/root" } end,
        })
        T.eq(ok, false)
        T.contains(tostring(err), "not root")

        -- Root by uid 0 alias
        ok, err = pcall(guide.validate_build_user, base_plan("toor"), {
            euid = 0,
            lookup_user = function() return { name = "toor", uid = 0, gid = 0, home = "/root" } end,
        })
        T.eq(ok, false)
        T.contains(tostring(err), "not root")

        -- Unwritable source directory
        ok, err = pcall(guide.validate_build_user, base_plan("builder"), {
            euid = 0,
            lookup_user = function() return { name = "builder", uid = 1000, gid = 1000, home = "/home/builder" } end,
            check_writable = function(_, _, label)
                return label ~= "source directory"
            end,
        })
        T.eq(ok, false)
        T.contains(tostring(err), "cannot write to source directory")

        -- Unwritable work directory
        ok, err = pcall(guide.validate_build_user, base_plan("builder"), {
            euid = 0,
            lookup_user = function() return { name = "builder", uid = 1000, gid = 1000, home = "/home/builder" } end,
            check_writable = function(_, _, label)
                return label ~= "work directory"
            end,
        })
        T.eq(ok, false)
        T.contains(tostring(err), "cannot write to work directory")
    end)
end)

S.test("root with --build-user runs steps 1, 3, 5 via runuser with HOME and steps 2, 4 as root", function()
    T.with_tempdir(function(tmp)
        local repos = tmp .. "/repos"
        local work = tmp .. "/work"
        assert(fs.makedirs(repos))
        assert(fs.makedirs(work))

        local calls = {}
        local function fake_run(argv, run_opts)
            calls[#calls + 1] = { argv = argv, env = run_opts and run_opts.env or nil }
            if table.concat(argv, " "):find("main.lua deps ", 1, true) then
                return { code = 0, stdout = '{"missing": ["cairo"]}\n', stderr = "" }
            end
            return { code = 0, stdout = "", stderr = "" }
        end

        local apply_seen = false
        local _, io_out = make_io({})
        local plan = {
            source = "internet",
            repos = repos,
            work = work,
            root = "/",
            cultivar = "Bear Swamp",
            cultivar_ref = "origin/dev",
            script = "/tmp/grow/main.lua",
            build_user = "builder",
            essential_only = true,
            missing_packages = { "mesa" },
            container = "podman",
        }

        guide.run_confirmed(plan, {
            apply = function(p, bu)
                apply_seen = true
                T.eq(bu.name, "builder")
                T.eq(p.root, "/")
            end,
        }, io_out, {
            euid = 0,
            lookup_user = function(name)
                T.eq(name, "builder")
                return { name = "builder", uid = 1000, gid = 1000, home = "/home/builder" }
            end,
            check_writable = function() return true end,
            run_cmd = fake_run,
        })

        T.eq(apply_seen, true)
        -- Expect 6 commands: fetch, check-sources, deps, pacman, build, verify
        T.eq(#calls, 6)
        local function joined(c) return table.concat(c.argv, " ") end

        -- Step 1a: fetch as builder with HOME=/home/builder
        T.contains(joined(calls[1]), "/usr/bin/runuser -u builder -- /usr/bin/env HOME=/home/builder")
        T.contains(joined(calls[1]), "/usr/bin/lua5.5 -E /tmp/grow/main.lua fetch")
        T.eq(calls[1].env.HOME, "/home/builder")

        -- Step 1b: check-sources as builder
        T.contains(joined(calls[2]), "/usr/bin/runuser -u builder -- /usr/bin/env HOME=/home/builder")
        T.contains(joined(calls[2]), "/usr/bin/lua5.5 -E /tmp/grow/main.lua check-sources")

        -- Step 2a: the package list comes from the build user, because Git
        -- refuses to let root read that user's clones
        T.contains(joined(calls[3]), "/usr/bin/runuser -u builder -- /usr/bin/env HOME=/home/builder")
        T.contains(joined(calls[3]), "main.lua deps --json")
        T.contains(joined(calls[3]), "--cultivar-ref origin/dev")

        -- Step 2b: pacman directly as root (no pkexec, no runuser)
        T.eq(calls[4].argv[1], "/usr/bin/pacman")
        T.contains(joined(calls[4]), "cairo")
        T.eq(joined(calls[4]):find("mesa", 1, true), nil)

        -- Step 3: build as builder with --essential-only
        T.contains(joined(calls[5]), "/usr/bin/runuser -u builder -- /usr/bin/env HOME=/home/builder")
        T.contains(joined(calls[5]), "/usr/bin/lua5.5 -E /tmp/grow/main.lua build")
        T.contains(joined(calls[5]), "--essential-only")

        -- Step 5: verify as builder with HOME=/home/builder
        T.contains(joined(calls[6]), "/usr/bin/runuser -u builder -- /usr/bin/env HOME=/home/builder")
        T.contains(joined(calls[6]), "/usr/bin/lua5.5 -E /tmp/grow/main.lua verify --root /")
        T.eq(calls[6].env.HOME, "/home/builder")

        -- Container completion text omits desktop session test
        T.contains(io_out.text(), "/usr/bin/tam look --pipe")
        T.eq(io_out.text():find("tam-desktop-test", 1, true), nil)
    end)
end)

local function alpine_plan(tmp)
    write_file(tmp .. "/root/usr/lib/os-release", 'ID=alpine\nPRETTY_NAME="Alpine Linux v3.25"\n')
    write_file(tmp .. "/root/lib/apk/db/installed", "P:busybox\n")
    return {
        source = "internet", repos = tmp, work = tmp, root = tmp .. "/root", rootstock = "alpine-openrc",
        cultivar = "Bear Swamp", cultivar_ref = "HEAD", script = "/tmp/grow/main.lua", build_user = "builder",
    }
end

S.test("Alpine uses lua5.5 for the build user and apk for packages", function()
    T.with_tempdir(function(tmp)
        local plan = alpine_plan(tmp)
        local calls = {}
        local opts = {
            euid = 0, check_writable = function() return true end,
            lookup_user = function() return { name = "builder", uid = 1000, gid = 1000, home = "/home/builder" } end,
            run_cmd = function(argv)
                calls[#calls + 1] = table.concat(argv, " ")
                return { code = 0, stdout = '{"missing": ["elogind"]}', stderr = "" }
            end,
        }
        local _, io_out = make_io({})
        local ok, err = pcall(guide.run_confirmed, plan, { apply = function() end }, io_out, opts)
        T.eq(ok, false)
        T.contains(tostring(err), "requires target root /")
        T.contains(tostring(err), "/etc/apk/repositories")
        T.eq(#calls, 3)
        for _, call in ipairs(calls) do T.contains(call, "/usr/bin/lua5.5 -E /tmp/grow/main.lua") end
        T.contains(calls[3], "deps --json --root " .. plan.root)

        calls = {}
        plan.root = "/"
        guide.run_confirmed(plan, { fetch = function() end, build = function() end,
            apply = function() end, verify = function() end }, io_out, opts)
        T.eq(calls[2], "/sbin/apk add -- elogind")
        T.contains(io_out.text(), "run tam-desktop")
        -- A chosen mirror goes in front, in this command's own mount.
        T.eq(sources.site_words("alpine-openrc", nil), {})
        local words = require("tam_rootstock.source").site_from(require("tam_rootstock.alpine"),
            "http://mirror.example.invalid/alpine", function() return true end)
        with_site_words(function()
            calls = {}
            plan.pkg_url = "http://mirror.example.invalid/alpine"
            guide.run_confirmed(plan, { fetch = function() end, build = function() end,
                apply = function() end, verify = function() end }, io_out, opts)
        end)
        T.eq(calls[2], table.concat(words, " ") .. " /sbin/apk add -- elogind")
    end)
end)

S.test("Alpine offers only the Internet source and requires root", function()
    T.with_tempdir(function(tmp)
        alpine_plan(tmp)
        local function attempt(extra)
            local io_in, io_out = make_io({})
            local opts = {
                root = tmp .. "/root", repos = tmp .. "/none", work = tmp, sysfs_root = tmp .. "/sys", dry_run = true,
                look_report = { system = {}, cpu = {}, os = { machine = "x86_64" } },
                build_problems = {}, runtime_problems = {},
                probe_local = function() return true, "tunnel" end, probe_internet = function() return true, "up" end,
                io_in = io_in, io_out = io_out,
            }
            for key, value in pairs(extra) do opts[key] = value end
            local ok, result = pcall(guide.run, opts)
            return ok, result, io_out.text()
        end
        local ok, result, text = attempt({ yes = true })
        T.ok(ok, tostring(result))
        T.eq(result.plan.source, "internet")
        T.contains(text, "listed after the sources are fetched")
        T.not_contains(text, "pacman")
        T.not_contains(text, "Arch rootstock")
        T.not_contains(text, "systemd")
        ok, result = attempt({ source = "media" })
        T.eq(ok, false)
        T.contains(tostring(result), "Arch packages only")
        ok, result = pcall(guide.validate_build_user, { rootstock = "alpine-openrc", root = "/" }, { euid = 1000 })
        T.eq(ok, false)
        T.contains(tostring(result), "make install BUILD_USER=NAME")
    end)
end)

local function void_plan(tmp)
    write_file(tmp .. "/root/usr/lib/os-release", 'ID="void"\nPRETTY_NAME="Void Linux"\n')
    write_file(tmp .. "/root/var/db/xbps/pkgdb-0.38.plist",
        '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict></dict></plist>\n')
    write_file(tmp .. "/root/etc/sv/dbus/run", "#!/bin/sh\n")
    write_file(tmp .. "/root/etc/sv/elogind/run", "#!/bin/sh\n")
    write_file(tmp .. "/root/etc/sv/polkitd/run", "#!/bin/sh\n")
    write_file(tmp .. "/root/etc/sv/NetworkManager/run", "#!/bin/sh\n")
    assert(fs.makedirs(tmp .. "/root/var/service"))
    assert(fs.symlink("/etc/sv/dhcpcd", tmp .. "/root/var/service/dhcpcd"))
    return {
        source = "internet", repos = tmp, work = tmp, root = tmp .. "/root", rootstock = "void-runit",
        cultivar = "Bear Swamp", cultivar_ref = "HEAD", script = "/tmp/grow/main.lua", build_user = "builder",
    }
end

S.test("Void uses lua5.5 for the build user and xbps-install for packages", function()
    T.with_tempdir(function(tmp)
        local plan = void_plan(tmp)
        local calls = {}
        local opts = {
            euid = 0, check_writable = function() return true end,
            lookup_user = function() return { name = "builder", uid = 1000, gid = 1000, home = "/home/builder" } end,
            run_cmd = function(argv)
                calls[#calls + 1] = table.concat(argv, " ")
                return { code = 0, stdout = '{"missing": ["elogind"]}', stderr = "" }
            end,
        }
        local _, io_out = make_io({})
        local ok, err = pcall(guide.run_confirmed, plan, { apply = function() end }, io_out, opts)
        T.eq(ok, false)
        T.contains(tostring(err), "requires target root /")
        T.contains(tostring(err), "xbps-install -S")
        T.eq(#calls, 3)
        for _, call in ipairs(calls) do T.contains(call, "/usr/bin/lua5.5 -E /tmp/grow/main.lua") end
        T.contains(calls[3], "deps --json --root " .. plan.root)

        calls = {}
        plan.root = "/"
        guide.run_confirmed(plan, { fetch = function() end, build = function() end,
            apply = function() end, verify = function() end }, io_out, opts)
        T.eq(calls[2], "/usr/bin/xbps-install -Sy -- elogind")
        with_site_words(function()
            calls = {}
            plan.pkg_url = "http://mirror.example.invalid/void"
            guide.run_confirmed(plan, { fetch = function() end, build = function() end,
                apply = function() end, verify = function() end }, io_out, opts)
            plan.pkg_url = nil
        end)
        T.contains(calls[2], " /etc/xbps.d/00-repository-main.conf repository=http://mirror.example.invalid/void/current")
        T.contains(calls[2], " /usr/bin/xbps-install -Sy -- elogind")
        T.contains(io_out.text(), "usermod -aG network NAME")
        T.contains(io_out.text(), "To go back to the network services you have now:\n  rm -f /var/service/NetworkManager")
        T.not_contains(io_out.text(), "ln -s /etc/sv/dhcpcd /var/service/")
        T.contains(io_out.text(), "run tam-desktop")
        -- elogind's seat rules reach udev only at the next start (K87).
        local text = io_out.text()
        local restart = text:find("Then restart the computer", 1, true)
        T.ok(restart, "Void next steps say to restart")
        T.ok(restart > text:find("To go back to the network services", 1, true), "restart follows the handover")
        T.ok(restart < text:find("run tam-desktop", restart, true), "restart precedes tam-desktop")
        T.contains(text, "cannot take GPU")
    end)
end)

S.test("Void offers only the Internet source and requires root", function()
    T.with_tempdir(function(tmp)
        void_plan(tmp)
        local function attempt(extra)
            local io_in, io_out = make_io({})
            local opts = {
                root = tmp .. "/root", repos = tmp .. "/none", work = tmp, sysfs_root = tmp .. "/sys", dry_run = true,
                look_report = { system = {}, cpu = {}, os = { machine = "x86_64" } },
                build_problems = {}, runtime_problems = {},
                probe_local = function() return true, "tunnel" end, probe_internet = function() return true, "up" end,
                io_in = io_in, io_out = io_out,
            }
            for key, value in pairs(extra) do opts[key] = value end
            local ok, result = pcall(guide.run, opts)
            return ok, result, io_out.text()
        end
        local ok, result, text = attempt({ yes = true })
        T.ok(ok, tostring(result))
        T.eq(result.plan.source, "internet")
        T.contains(text, "Void packages:")
        T.contains(text, "listed after the sources are fetched")
        T.not_contains(text, "pacman")
        T.not_contains(text, "Arch rootstock")
        T.not_contains(text, "systemd")
        ok, result = attempt({ source = "media" })
        T.eq(ok, false)
        T.contains(tostring(result), "Arch packages only")
        ok, result = attempt({ source = "local" })
        T.eq(ok, false)
        T.contains(tostring(result), "Arch packages only")
        ok, result = pcall(guide.validate_build_user, { rootstock = "void-runit", root = "/" }, { euid = 1000 })
        T.eq(ok, false)
        T.contains(tostring(result), "make install BUILD_USER=NAME")
    end)
end)

S.test("build-user package list failures stop at step 2 instead of falling back", function()
    T.with_tempdir(function(tmp)
        local cases = {
            { result = { code = 1, stdout = "", stderr = "Invalid cultivar revision" }, want = "Invalid cultivar revision" },
            { result = { code = 0, stdout = "not json", stderr = "" }, want = "could not read the cultivar's package list" },
            { result = { code = 0, stdout = '{"missing": ["--root=/mnt"]}', stderr = "" }, want = "invalid package name" },
        }
        for _, case in ipairs(cases) do
            local pacman_ran = false
            local _, io_out = make_io({})
            local ok, err = pcall(guide.run_confirmed, {
                source = "internet", repos = tmp, work = tmp, root = "/",
                cultivar = "Bear Swamp", cultivar_ref = "HEAD",
                script = "/tmp/grow/main.lua", build_user = "builder",
                missing_packages = { "mesa" },
            }, { fetch = function() end }, io_out, {
                euid = 0,
                lookup_user = function()
                    return { name = "builder", uid = 1000, gid = 1000, home = "/home/builder" }
                end,
                check_writable = function() return true end,
                run_cmd = function(argv)
                    if argv[1] == "/usr/bin/pacman" then pacman_ran = true end
                    return case.result
                end,
            })
            T.eq(ok, false)
            T.contains(tostring(err), "step [2/5]")
            T.contains(tostring(err), case.want)
            T.eq(pacman_ran, false)
        end
    end)
end)

S.test("non-root guide keeps the pkexec route for packages and live apply", function()
    T.with_tempdir(function(tmp)
        local manifest = require("tam_grow.manifest")
        local sha256 = require("tam.sha256")
        local work = tmp .. "/work"
        local staging = work .. "/stages/tmp"
        write_file(staging .. "/payload/usr/lib/tamlinux/current/VERSION", "0.8.5\n")
        local files = manifest.inventory(staging .. "/payload")
        local raw = manifest.encode({ format = 1, version = "0.8.5", components = {}, files = files })
        local digest = sha256.hex(raw)
        local stage = work .. "/stages/" .. digest
        assert(fs.rename(staging, stage))
        write_file(stage .. "/manifest.json", raw)
        assert(fs.symlink("stages/" .. digest, work .. "/build"))

        local calls = {}
        local function fake_run(argv)
            calls[#calls + 1] = argv
            return { code = 0, stdout = "", stderr = "" }
        end

        local _, io_out = make_io({})
        local plan = {
            source = "internet",
            repos = tmp .. "/repos",
            work = work,
            root = "/",
            cultivar = "Bear Swamp",
            cultivar_ref = "HEAD",
            script = "/tmp/grow/main.lua",
            skip_fetch = true,
            missing_packages = { "mesa" },
        }

        guide.run_confirmed(plan, {
            build = function() end,
            verify = function() end,
        }, io_out, {
            euid = 1000,
            run_cmd = fake_run,
        })

        T.eq(#calls, 2)
        T.eq(calls[1][1], "/usr/bin/pkexec")
        T.eq(calls[1][2], "/usr/bin/pacman")
        T.eq(calls[2][1], "/usr/bin/pkexec")
        T.eq(calls[2][2], "/usr/bin/lua5.5")
        T.contains(table.concat(calls[2], " "), "install --stage")
    end)
end)

S.test("container mode detects Podman, Docker, and env var, treats unknown link state as undecided, and suggests removing container", function()
    T.with_tempdir(function(tmp)
        local sys = tmp .. "/sysfs"
        write_file(sys .. "/sys/class/net/tap0/operstate", "unknown\n")
        write_file(sys .. "/sys/class/net/tap0/driver", "tun\n")
        write_file(sys .. "/sys/class/dmi/id/sys_vendor", "Apple Inc.\n")
        write_file(sys .. "/sys/class/dmi/id/product_name", "MacBookPro11,3\n")

        -- Podman via /run/.containerenv
        local pod_root = tmp .. "/podman"
        write_file(pod_root .. "/usr/lib/os-release", 'ID=arch\nPRETTY_NAME="Arch Linux"\n')
        write_file(pod_root .. "/run/.containerenv", "")
        local report = guide.probe_system({
            root = pod_root,
            sysfs_root = sys,
            look_report = { os = { machine = "x86_64" } },
            build_problems = {},
            runtime_problems = {},
            missing_packages = {},
        })
        T.eq(report.container, "podman")
        local probes = guide.format_probes(report)
        T.contains(probes, "container (podman); host hardware probes do not apply")
        T.eq(probes:find("MacBookPro11,3", 1, true), nil)
        T.eq(probes:find("Hardware diagnostics:", 1, true), nil)

        -- Network state "unknown" is treated as undecided and available
        local detected = guide.detect_sources(report, {
            probe_local = function() return false, "off" end,
            probe_media = function() return false, "off" end,
        })
        T.eq(detected[3].id, "internet")
        T.eq(detected[3].available, true)
        T.contains(detected[3].detail, "state unknown; will try")

        -- Preview suggests removing the container instead of Snapper
        local plan = guide.build_plan(report, { id = "internet", detail = detected[3].detail }, {
            build_user = "builder",
        })
        local preview = guide.format_preview(plan)
        T.contains(preview, "Build user:    builder")
        T.contains(preview, "remove the container to undo")
        T.eq(preview:find("Snapper", 1, true), nil)

        -- Docker via /.dockerenv
        local doc_root = tmp .. "/docker"
        write_file(doc_root .. "/usr/lib/os-release", 'ID=arch\nPRETTY_NAME="Arch Linux"\n')
        write_file(doc_root .. "/.dockerenv", "")
        local doc_report = guide.probe_system({
            root = doc_root,
            sysfs_root = sys,
            look_report = { os = { machine = "x86_64" } },
            build_problems = {},
            runtime_problems = {},
            missing_packages = {},
        })
        T.eq(doc_report.container, "docker")

        -- Generic container via env var
        local env_root = tmp .. "/envroot"
        write_file(env_root .. "/usr/lib/os-release", 'ID=arch\nPRETTY_NAME="Arch Linux"\n')
        local env_report = guide.probe_system({
            root = env_root,
            sysfs_root = sys,
            env = { container = "oci" },
            look_report = { os = { machine = "x86_64" } },
            build_problems = {},
            runtime_problems = {},
            missing_packages = {},
        })
        T.eq(env_report.container, "oci")
    end)
end)

local function gentoo_plan(tmp)
    write_file(tmp .. "/root/usr/lib/os-release", "ID='gentoo'\nPRETTY_NAME='Gentoo Linux'\nVERSION_ID='2.18'\n")
    assert(fs.makedirs(tmp .. "/root/var/db/pkg"))
    assert(fs.makedirs(tmp .. "/root/etc/runlevels/default"))
    assert(fs.makedirs(tmp .. "/root/etc/runlevels/boot"))
    assert(fs.symlink("/etc/init.d/net.lo", tmp .. "/root/etc/runlevels/boot/net.lo"))
    assert(fs.symlink("/etc/init.d/dhcpcd", tmp .. "/root/etc/runlevels/default/dhcpcd"))
    return {
        source = "internet", repos = tmp, work = tmp, root = tmp .. "/root", rootstock = "gentoo-openrc",
        cultivar = "Bear Swamp", cultivar_ref = "HEAD", script = "/tmp/grow/main.lua", build_user = "builder",
        pkg_url = "http://mirror.example.invalid/gentoo", jobs = 2,
    }
end

S.test("Gentoo uses lua5.5, emerge with mirror env, bounded jobs, and reversible NetworkManager handover", function()
    T.with_tempdir(function(tmp)
        local plan = gentoo_plan(tmp)
        local calls = {}
        local opts = {
            euid = 0, check_writable = function() return true end,
            lookup_user = function() return { name = "builder", uid = 1000, gid = 1000, home = "/home/builder" } end,
            run_cmd = function(argv)
                calls[#calls + 1] = table.concat(argv, " ")
                return { code = 0, stdout = '{"missing": ["sys-auth/elogind", "media-video/pipewire"]}', stderr = "" }
            end,
        }
        local _, io_out = make_io({})
        local ok, err = pcall(guide.run_confirmed, plan, { apply = function() end }, io_out, opts)
        T.eq(ok, false)
        T.contains(tostring(err), "requires target root /")
        T.contains(tostring(err), "Portage binary host")
        T.eq(#calls, 3)
        for _, call in ipairs(calls) do T.contains(call, "/usr/bin/lua5.5 -E /tmp/grow/main.lua") end
        T.contains(calls[2], "--pkg-url http://mirror.example.invalid/gentoo")
        T.contains(calls[3], "deps --json --root " .. plan.root)

        calls = {}
        plan.root = "/"
        guide.run_confirmed(plan, { fetch = function() end, apply = function() end, verify = function() end }, io_out, opts)
        local only = " /usr/bin/unshare -m /bin/sh -c " .. require("tam_rootstock.source").portage_only
        T.eq(calls[2], "/usr/bin/env GENTOO_MIRRORS=http://mirror.example.invalid/gentoo" .. only
            .. " http://mirror.example.invalid/gentoo/releases/amd64/binpackages/23.0/x86-64"
            .. " /usr/bin/emerge --noreplace --getbinpkg --binpkg-respect-use=y --autounmask=n -- sys-auth/elogind media-video/pipewire")
        T.contains(calls[3], "build --repos")
        T.contains(calls[3], "--jobs 2")

        -- A folder: Portage reads source files only from a plain path.
        calls = {}
        plan.pkg_url = "file:///run/tam-source/distro/gentoo"
        guide.run_confirmed(plan, { fetch = function() end, apply = function() end, verify = function() end }, io_out, opts)
        T.contains(calls[2], " GENTOO_MIRRORS=/run/tam-source/distro/gentoo/distfiles" .. only
            .. " file:///run/tam-source/distro/gentoo/releases/amd64/binpackages/23.0/x86-64 /usr/bin/emerge ")

        -- Without --pkg-url, run plain emerge.
        calls = {}
        plan.pkg_url = nil
        guide.run_confirmed(plan, { fetch = function() end, build = function() end, apply = function() end, verify = function() end }, io_out, opts)
        T.eq(calls[2], "/usr/bin/emerge --noreplace --getbinpkg --binpkg-respect-use=y --autounmask=n -- sys-auth/elogind media-video/pipewire")

        -- With real isolated root (container=nil), prints dbus/elogind, plugdev, reversible NM handover, and restart notice.
        local preview_plan = gentoo_plan(tmp .. "/post")
        preview_plan.root = tmp .. "/post/root"
        local _, post_out = make_io({})
        guide.run_confirmed(preview_plan, {
            fetch = function() end, deps = function() end, build = function() end,
            apply = function() end, verify = function() end,
        }, post_out, opts)
        local text = post_out.text()
        T.contains(text, "rc-update add dbus default && rc-service dbus start")
        T.contains(text, "rc-update add elogind default && rc-service elogind start")
        T.contains(text, "usermod -aG plugdev NAME")
        T.contains(text, "usermod -aG video NAME")
        T.contains(text, "rc-update del dhcpcd default && rc-service dhcpcd stop")
        T.contains(text, "rc-update add NetworkManager default && rc-service NetworkManager start")
        T.contains(text, "rc-service NetworkManager stop && rc-update del NetworkManager default")
        T.contains(text, "rc-update add dhcpcd default && rc-service dhcpcd start")
        T.contains(text, "Then restart the computer")
        T.contains(text, "run tam-desktop")
        T.not_contains(text, "setup-devd")
        T.not_contains(text, "rc-update add polkit")
    end)
end)

S.test("Gentoo guide offers only Internet, rejects bad routes/options before changes, previews mirror and jobs, and cancels cleanly", function()
    T.with_tempdir(function(tmp)
        gentoo_plan(tmp)
        local function attempt(extra)
            local io_in, io_out = make_io(extra.answers or {})
            local opts = {
                root = tmp .. "/root", repos = tmp .. "/none", work = tmp, sysfs_root = tmp .. "/sys",
                look_report = { system = {}, cpu = {}, os = { machine = "x86_64" } },
                build_problems = {}, runtime_problems = {},
                probe_local = function() return true, "tunnel" end, probe_internet = function() return true, "up" end,
                io_in = io_in, io_out = io_out,
            }
            for key, value in pairs(extra) do
                if key ~= "answers" then opts[key] = value end
            end
            local ok, result = pcall(guide.run, opts)
            return ok, result, io_out.text()
        end
        local ok, result, text = attempt({ yes = true, dry_run = true, pkg_url = "http://mirror.example.invalid/gentoo", jobs = "2" })
        T.ok(ok, tostring(result))
        T.eq(result.plan.source, "internet")
        T.contains(text, "Gentoo packages:")
        T.contains(text, "Mirror:        http://mirror.example.invalid/gentoo")
        T.contains(text, "Build jobs:    2")
        T.contains(text, "listed after the sources are fetched")
        T.not_contains(text, "pacman")
        T.not_contains(text, "Arch rootstock")
        T.not_contains(text, "systemd")

        -- Cancel leaves target untouched.
        ok, result, text = attempt({ source = "internet", answers = { "n" } })
        T.ok(ok, tostring(result))
        T.eq(result.cancelled, true)
        T.contains(text, "Installation cancelled. No changes were made to the system.")
        T.eq(fs.exists(tmp .. "/root/usr/lib/tamlinux"), false)

        for _, bad_source in ipairs({ "media", "local" }) do
            ok, result = attempt({ source = bad_source })
            T.eq(ok, false)
            T.contains(tostring(result), "Arch packages only")
            T.contains(tostring(result), "--pkg-url")
        end

        ok, result = attempt({ source = "internet", pkg_url = "ftp://bad/gentoo" })
        T.eq(ok, false)
        T.contains(tostring(result), "unsupported mirror URL scheme")

        ok, result = attempt({ source = "internet", jobs = "0" })
        T.eq(ok, false)
        T.contains(tostring(result), "invalid --jobs value")

        ok, result = pcall(guide.validate_build_user, { rootstock = "gentoo-openrc", root = "/" }, { euid = 1000 })
        T.eq(ok, false)
        T.contains(tostring(result), "make install BUILD_USER=NAME")
    end)
end)

return S
