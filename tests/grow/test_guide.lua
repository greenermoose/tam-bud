local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;"
    .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local fs = require("tam.posix")
local guide = require("tam_grow.guide")
local S = T.suite("Grow guided installation")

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

return S
