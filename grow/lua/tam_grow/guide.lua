-- Guided Tamlinux installation from a tam-bud checkout.
local ffi = require("ffi")
local fs = require("tam.posix")
local json = require("tam.json")
local proc = require("tam.proc")
local build = require("tam_grow.build")
local manifest = require("tam_grow.manifest")
local preflight = require("tam_grow.preflight")
local sources = require("tam_grow.sources")
local transaction = require("tam_grow.transaction")
local verify = require("tam_grow.verify")

local M = {}
local C = ffi.C

local base_env = { PATH = "/usr/bin:/bin", LC_ALL = "C.UTF-8" }

local function trim(text)
    return (tostring(text or ""):match("^%s*(.-)%s*$"))
end

local function read_line(path)
    if not fs.is_file(path) then return nil end
    local ok, data = pcall(fs.read_file, path)
    if not ok or not data then return nil end
    local first = data:match("^([^\r\n]*)")
    local value = trim(first or "")
    return value ~= "" and value or nil
end

local function sys_path(sysfs_root, rel)
    if sysfs_root and sysfs_root ~= "" then
        return fs.join(sysfs_root, rel)
    end
    return "/" .. rel
end

local function list_sorted(dir)
    if not fs.is_dir(dir) then return {} end
    local ok, items = pcall(fs.listdir, dir)
    if not ok or not items then return {} end
    table.sort(items)
    return items
end

local function find_tam_binary(opts)
    if opts.tam_bin and fs.is_file(opts.tam_bin) then return opts.tam_bin end
    local grow_dir = opts.grow_dir
    if grow_dir then
        local checkout = fs.dirname(grow_dir)
        for _, rel in ipairs({ "build/bootstrap/usr/bin/tam", "build/tam" }) do
            local candidate = fs.join(checkout, rel)
            if fs.is_file(candidate) then return candidate end
        end
    end
    if fs.is_file("/usr/bin/tam") then return "/usr/bin/tam" end
    return nil
end

local function probe_tam_look(opts)
    if opts.look_report then return opts.look_report end
    local bin = find_tam_binary(opts)
    if not bin then return nil end
    local env = { PATH = "/usr/bin:/bin", LC_ALL = "C.UTF-8" }
    if opts.sysfs_root and opts.sysfs_root ~= "" then
        env.TAM_HARDWARE_SYSFS_ROOT = opts.sysfs_root
    end
    local res = proc.run({ bin, "look", "--json" }, { env = env, capture = true })
    if res.code ~= 0 or trim(res.stdout) == "" then return nil end
    local ok, decoded = pcall(json.decode, res.stdout)
    if ok and type(decoded) == "table" then return decoded end
    return nil
end

local function probe_storage(sysfs_root)
    local devices = {}
    local block_dir = sys_path(sysfs_root, "sys/block")
    for _, name in ipairs(list_sorted(block_dir)) do
        if not name:match("^loop") and not name:match("^ram")
            and not name:match("^zram") and not name:match("^dm%-")
            and not name:match("^sr") then
            local base = fs.join(block_dir, name)
            local sectors = tonumber(read_line(fs.join(base, "size")) or "0") or 0
            local gib = sectors > 0 and (sectors * 512) / (1024 * 1024 * 1024) or 0
            local model = read_line(fs.join(base, "device/model")) or "unknown"
            local removable = read_line(fs.join(base, "removable")) == "1"
            local rotational = read_line(fs.join(base, "queue/rotational")) == "1"
            devices[#devices + 1] = {
                name = name,
                model = model,
                gib = gib,
                removable = removable,
                kind = rotational and "HDD" or "SSD",
            }
        end
    end
    return devices
end

local function probe_network(sysfs_root)
    local interfaces = {}
    local net_dir = sys_path(sysfs_root, "sys/class/net")
    for _, name in ipairs(list_sorted(net_dir)) do
        if name ~= "lo" then
            local base = fs.join(net_dir, name)
            local state = read_line(fs.join(base, "operstate")) or "unknown"
            local wireless = fs.is_dir(fs.join(base, "wireless"))
            local driver_link = fs.join(base, "device/driver")
            local driver = "unknown"
            if fs.is_link(driver_link) then
                local ok, target = pcall(fs.readlink, driver_link)
                if ok and target then driver = fs.basename(target) end
            elseif fs.is_file(fs.join(base, "driver")) then
                driver = read_line(fs.join(base, "driver")) or "unknown"
            end
            interfaces[#interfaces + 1] = {
                name = name,
                state = state,
                kind = wireless and "wifi" or "ethernet",
                driver = driver,
            }
        end
    end
    return interfaces
end

local function probe_apple_hardware(sysfs_root, vendor, product)
    local is_apple = (vendor and vendor:lower():find("apple", 1, true) ~= nil)
        or (product and product:lower():find("mac", 1, true) ~= nil)
    local info = {
        is_apple = is_apple,
        notes = {},
        applesmc = false,
        display_backlight = nil,
        kbd_backlight = false,
        broadcom_pci = {},
    }
    local hwmon_dir = sys_path(sysfs_root, "sys/class/hwmon")
    for _, entry in ipairs(list_sorted(hwmon_dir)) do
        if read_line(fs.join(hwmon_dir, entry, "name")) == "applesmc" then
            info.applesmc = true
            break
        end
    end
    local bl_dir = sys_path(sysfs_root, "sys/class/backlight")
    for _, entry in ipairs(list_sorted(bl_dir)) do
        info.display_backlight = entry
        break
    end
    if fs.is_dir(sys_path(sysfs_root, "sys/class/leds/smc::kbd_backlight")) then
        info.kbd_backlight = true
    end
    local pci_dir = sys_path(sysfs_root, "sys/bus/pci/devices")
    for _, dev in ipairs(list_sorted(pci_dir)) do
        local vend = read_line(fs.join(pci_dir, dev, "vendor"))
        local prod = read_line(fs.join(pci_dir, dev, "device"))
        if vend == "0x14e4" and (prod == "0x4331" or prod == "0x43a0" or prod == "0x432b") then
            local label = prod == "0x4331" and "BCM4331 (14e4:4331, b43-firmware)"
                or (prod == "0x432b" and "BCM4322 (14e4:432b, b43-fwcutter + b43-firmware)"
                or "BCM4360 (14e4:43a0, broadcom-wl-dkms)")
            info.broadcom_pci[#info.broadcom_pci + 1] = label
        end
    end
    if is_apple then
        if info.applesmc then
            info.notes[#info.notes + 1] = "Apple SMC detected; enable mbpfan before heavy source builds to prevent thermal throttling."
        end
        for _, card in ipairs(info.broadcom_pci) do
            info.notes[#info.notes + 1] = "Broadcom Wi-Fi detected: " .. card .. " (optional host-specific AUR firmware/driver)."
        end
        if info.display_backlight then
            info.notes[#info.notes + 1] = "Display backlight: " .. info.display_backlight
                .. (info.kbd_backlight and "; keyboard backlight: smc::kbd_backlight." or ".")
        end
    end
    return info
end

function M.probe_system(opts)
    opts = opts or {}
    local root = opts.root or "/"
    local sysfs_root = opts.sysfs_root or ""
    local look = probe_tam_look(opts)

    local dmi_dir = sys_path(sysfs_root, "sys/class/dmi/id")
    local hw = look and look.hardware or nil
    local vendor = (look and look.system and look.system.vendor)
        or (hw and hw.dmi and hw.dmi.board_vendor)
        or read_line(fs.join(dmi_dir, "sys_vendor")) or "unknown"
    local product = (look and look.system and look.system.product)
        or (hw and hw.dmi and hw.dmi.product_name)
        or read_line(fs.join(dmi_dir, "product_name")) or "unknown"
    local cpu = trim(
        (look and look.cpu and (look.cpu.brand or look.cpu.vendor))
        or (hw and hw.cpu and (hw.cpu.brand or hw.cpu.vendor))
        or "unknown"
    )
    local arch = (look and look.os and look.os.machine)
        or (hw and hw.architecture)
        or (look and look.host and look.host.architecture)
        or ffi.arch
    local os_pretty = read_line(fs.join(root, "usr/lib/os-release"))
    local os_name = "Arch Linux"
    if fs.is_file(fs.join(root, "usr/lib/os-release")) then
        local ok, raw = pcall(fs.read_file, fs.join(root, "usr/lib/os-release"))
        if ok and raw then
            local pretty = raw:match('PRETTY_NAME="([^"]+)"') or raw:match("PRETTY_NAME=([^\n]+)")
            if pretty then os_name = trim(pretty) end
        end
    end

    local storage = probe_storage(sysfs_root)
    local network = probe_network(sysfs_root)
    local apple = probe_apple_hardware(sysfs_root, vendor, product)
    local diagnostics = preflight.hardware_diagnostics({
        root = root,
        sysfs_root = sysfs_root,
    })

    local rootstock = preflight.detect_rootstock(root)
    local build_problems = opts.build_problems
    if rootstock ~= "void-runit" and not build_problems then
        local ok_bp, bp = pcall(preflight.build_problems, build.environment)
        build_problems = ok_bp and bp or { tostring(bp) }
    end
    local runtime_problems = opts.runtime_problems
    if not runtime_problems then
        local ok_rp, rp = pcall(preflight.runtime_problems, root)
        runtime_problems = ok_rp and rp or { tostring(rp) }
    end
    local missing_packages = opts.missing_packages
    if rootstock ~= "void-runit" and not missing_packages then
        local packages
        if opts.repos then
            local checkout = build.cultivar_repo_path(opts.repos, opts.cultivar_repo)
            if fs.exists(fs.join(checkout, ".git")) then
                local ok_ref, product_ref = pcall(build.resolve_cultivar_ref, checkout, opts.cultivar, opts.cultivar_ref)
                if ok_ref then
                    local ok_deps, deps = pcall(preflight.cultivar_dependencies, checkout, product_ref)
                    if ok_deps and deps then packages = preflight.pane_packages(deps) end
                end
            end
        end
        local ok_miss, miss = pcall(preflight.missing_pacman_packages, root, opts.arch_packages, packages)
        missing_packages = ok_miss and miss or {}
    end

    local active_scion = nil
    local ok_sys, system = pcall(transaction.new, root)
    if ok_sys then
        local ok_cur, cur = pcall(system.current, system)
        if ok_cur and cur and cur.current then
            local ok_man, man = pcall(system.manifest, system, cur.current)
            active_scion = {
                digest = cur.current,
                previous = cur.previous,
                version = ok_man and man and man.version or "unknown",
            }
        end
    end

    return {
        root = root,
        vendor = vendor,
        product = product,
        cpu = cpu,
        arch = arch,
        os_name = os_name,
        os_pretty = os_pretty,
        rootstock = rootstock,
        storage = storage,
        network = network,
        apple = apple,
        diagnostics = diagnostics,
        build_problems = build_problems or {},
        runtime_problems = runtime_problems,
        missing_packages = missing_packages or {},
        active_scion = active_scion,
    }
end

function M.format_probes(report)
    local lines = {
        "=== Tamlinux Guided Installation: System & Hardware Probes ===",
        ("  Computer:  %s %s (%s)"):format(report.vendor, report.product, report.arch),
        ("  CPU:       %s"):format(report.cpu),
        ("  Rootstock: %s (target root: %s)"):format(report.os_name, report.root),
    }

    if #report.storage == 0 then
        lines[#lines + 1] = "  Storage:   none detected (check SATA/NVMe cable or live media)"
    else
        for i, dev in ipairs(report.storage) do
            local label = i == 1 and "  Storage:   " or "             "
            lines[#lines + 1] = ("%s/dev/%s — %s (%.1f GiB, %s%s)")
                :format(label, dev.name, dev.model, dev.gib, dev.kind, dev.removable and ", removable" or "")
        end
    end

    if #report.network == 0 then
        lines[#lines + 1] = "  Network:   none detected (only loopback lo — use offline removable media or USB/Ethernet)"
    else
        for i, iface in ipairs(report.network) do
            local label = i == 1 and "  Network:   " or "             "
            lines[#lines + 1] = ("%s%s (%s, driver: %s, state: %s)")
                :format(label, iface.name, iface.kind, iface.driver, iface.state)
        end
    end

    if report.apple and report.apple.is_apple and #report.apple.notes > 0 then
        lines[#lines + 1] = "  Mac hardware notes:"
        for _, note in ipairs(report.apple.notes) do
            lines[#lines + 1] = "    - " .. note
        end
    end

    if report.diagnostics and #report.diagnostics.findings > 0 then
        local formatted = preflight.format_hardware_diagnostics(report.diagnostics)
        if formatted then lines[#lines + 1] = formatted end
    end

    if report.rootstock == "void-runit" then
        lines[#lines + 1] = "  Install readiness: " .. preflight.void_runtime_problem
        return table.concat(lines, "\n") .. "\n"
    end

    if #report.build_problems == 0 then
        lines[#lines + 1] = "  Build tools:      ready"
    else
        lines[#lines + 1] = ("  Build tools:      %d missing (%s)")
            :format(#report.build_problems, table.concat(report.build_problems, "; ", 1, math.min(#report.build_problems, 4)))
    end

    if #report.missing_packages == 0 then
        lines[#lines + 1] = "  Arch packages:    all declared ecosystem packages installed"
    else
        lines[#lines + 1] = ("  Arch packages:    %d missing (%s%s)")
            :format(#report.missing_packages,
                table.concat(report.missing_packages, " ", 1, math.min(#report.missing_packages, 8)),
                #report.missing_packages > 8 and " ..." or "")
    end

    return table.concat(lines, "\n") .. "\n"
end

local function default_probe_local(opts)
    local pkg_url = opts.pkg_url or sources.default_pkg_url
    local git_url = opts.git_url or sources.default_git_url
    local http_ok = proc.run({ "/usr/bin/curl", "-fsS", "--max-time", "2", pkg_url .. "/core.db" },
        { env = base_env, capture = true }).code == 0
    if not http_ok then return false, "idol SSH tunnel not active (127.0.0.1:8079 unreachable)" end
    local git_ok = proc.run({ "/usr/bin/git", "ls-remote", "--exit-code", git_url .. "/tamlinux", "HEAD" },
        { env = { PATH = "/usr/bin:/bin", LC_ALL = "C.UTF-8", GIT_TERMINAL_PROMPT = "0" }, capture = true }).code == 0
    if not git_ok then return false, "HTTP mirror reachable, but Git daemon (127.0.0.1:9418) unreachable" end
    return true, ("idol SSH tunnel active (%s, %s)"):format(git_url, pkg_url)
end

local function default_probe_media(opts)
    local candidates = {}
    if opts.media then candidates[#candidates + 1] = opts.media end
    candidates[#candidates + 1] = "/mnt/tam-media"
    for _, dir in ipairs(candidates) do
        if fs.is_file(fs.join(dir, sources.manifest_name)) then
            return true, "offline kit mounted at " .. dir, dir
        end
    end
    return false, "no offline kit detected (pass --media DIR or mount at /mnt/tam-media)", opts.media
end

local function default_probe_internet(report)
    for _, iface in ipairs(report.network or {}) do
        if iface.state == "up" then
            return true, ("public GitHub & Arch mirrors via %s (%s)"):format(iface.name, iface.kind)
        end
    end
    return false, "no active network interface detected"
end

function M.detect_sources(report, opts)
    opts = opts or {}
    local local_ok, local_detail
    if opts.probe_local then
        local_ok, local_detail = opts.probe_local()
    else
        local_ok, local_detail = default_probe_local(opts)
    end
    local media_ok, media_detail, media_dir
    if opts.probe_media then
        media_ok, media_detail, media_dir = opts.probe_media()
    else
        media_ok, media_detail, media_dir = default_probe_media(opts)
    end
    local net_ok, net_detail
    if opts.probe_internet then
        net_ok, net_detail = opts.probe_internet(report)
    else
        net_ok, net_detail = default_probe_internet(report)
    end
    return {
        { id = "local", label = "Direct local link (idol SSH tunnel)", available = local_ok, detail = local_detail },
        { id = "media", label = "Disconnected removable media", available = media_ok, detail = media_detail, media = media_dir },
        { id = "internet", label = "Public Internet", available = net_ok, detail = net_detail },
    }
end

function M.choose_source(detected, opts, io_in, io_out)
    io_out = io_out or io.stdout
    io_in = io_in or io.stdin
    if opts.source then
        for _, item in ipairs(detected) do
            if item.id == opts.source then
                return {
                    id = item.id,
                    media = opts.media or item.media,
                    detail = item.detail,
                }
            end
        end
        error("unknown source '" .. tostring(opts.source) .. "' (expected internet, local, or media)", 0)
    end

    io_out:write("\nAvailable installation sources:\n")
    local default_idx = 1
    local found_available = false
    for i, item in ipairs(detected) do
        local status = item.available and "available" or "unavailable"
        io_out:write(("  %d) %-8s [%s] — %s\n"):format(i, item.id, status, item.detail))
        if item.available and not found_available then
            default_idx = i
            found_available = true
        end
    end

    if opts.yes then
        local chosen = detected[default_idx]
        return { id = chosen.id, media = opts.media or chosen.media, detail = chosen.detail }
    end

    io_out:write(("Choose source [1-%d, default %d (%s), or 'q' to cancel]: "):format(
        #detected, default_idx, detected[default_idx].id))
    io_out:flush()
    local line = io_in:read("*l")
    if not line then return nil end
    local answer = trim(line):lower()
    if answer == "q" or answer == "quit" or answer == "cancel" then return nil end
    if answer == "" then
        local chosen = detected[default_idx]
        return { id = chosen.id, media = opts.media or chosen.media, detail = chosen.detail }
    end
    local idx = tonumber(answer)
    if idx and detected[idx] then
        local chosen = detected[idx]
        return { id = chosen.id, media = opts.media or chosen.media, detail = chosen.detail }
    end
    for _, item in ipairs(detected) do
        if item.id == answer then
            return { id = item.id, media = opts.media or item.media, detail = item.detail }
        end
    end
    error("invalid source selection: " .. answer, 0)
end

function M.build_plan(report, source_choice, opts)
    opts = opts or {}
    return {
        report = report,
        source = source_choice.id,
        source_detail = source_choice.detail,
        media = source_choice.media or opts.media,
        repos = opts.repos or "..",
        work = opts.work or "/tmp/tam-bud-grow",
        root = report.root or opts.root or "/",
        cultivar = opts.cultivar or "Bear Swamp",
        cultivar_repo = opts.cultivar_repo,
        cultivar_ref = opts.cultivar_ref or "HEAD",
        base_url = opts.base_url,
        git_url = opts.git_url,
        pkg_url = opts.pkg_url,
        arch_packages = opts.arch_packages,
        grow_dir = opts.grow_dir,
        script = opts.script,
        essential_only = opts.essential_only == true,
        skip_fetch = opts.skip_fetch == true,
        missing_packages = report.missing_packages or {},
        active_scion = report.active_scion,
    }
end

function M.format_preview(plan)
    local lines = {
        "",
        "=== Proposed Installation Plan ===",
        ("  Cultivar:      %s (ref: %s)"):format(plan.cultivar, plan.cultivar_ref),
        ("  Source:        %s (%s)"):format(plan.source, plan.source_detail or ""),
        ("  Target root:   %s"):format(plan.root),
        ("  Source cache:  %s"):format(plan.repos),
        ("  Build workdir: %s"):format(plan.work),
        ("  Guide volume:  %s"):format(plan.essential_only and "Volume 0 (essential only, without Volume 1)" or "Volume 0 + Volume 1 (full Guide)"),
    }

    if #plan.missing_packages > 0 then
        lines[#lines + 1] = ("  Packages to install (%d): %s"):format(#plan.missing_packages, table.concat(plan.missing_packages, " "))
    else
        lines[#lines + 1] = "  Packages to install: none (all declared Arch ecosystem packages present)"
    end

    lines[#lines + 1] = "  Proposed system changes:"
    lines[#lines + 1] = "    - Stage versioned cultivar tree under /usr/lib/tamlinux/versions/<digest>"
    lines[#lines + 1] = "    - Point /usr/lib/tamlinux/current, /usr/bin/tam, /usr/bin/tamlinux, and /usr/share/doc/tamlinux to the new scion"
    lines[#lines + 1] = "    - Install /etc/profile.d/tamlinux.sh and native systemd user session units"

    if plan.active_scion then
        lines[#lines + 1] = ("  Recovery point: active scion Tamlinux %s (%s) — roll back anytime with 'tam grow rollback'")
            :format(plan.active_scion.version, plan.active_scion.digest:sub(1, 12))
    else
        lines[#lines + 1] = "  Recovery point: bare Arch rootstock (no active scion) — create a Snapper snapshot first if desired; undo with 'tam chop' or 'tam grow uninstall'"
    end

    return table.concat(lines, "\n") .. "\n"
end

function M.confirm(prompt, io_in, io_out)
    io_in = io_in or io.stdin
    io_out = io_out or io.stdout
    io_out:write(prompt or "\nProceed with Tamlinux installation? [y/N]: ")
    io_out:flush()
    local line = io_in:read("*l")
    if not line then return false end
    local answer = trim(line):lower()
    return answer == "y" or answer == "yes"
end

function M.recovery_guidance(step_index, step_name, err, plan)
    local lines = {
        "",
        ("=== Installation stopped at step [%d/5]: %s ==="):format(step_index, step_name),
        "  Cause: " .. tostring(err):gsub("^[^\n]+%.lua:%d+: ", ""),
        "  Recovery instructions:",
    }
    if step_index == 1 then
        lines[#lines + 1] = ("    - Source acquisition failed (%s). No system files were modified."):format(plan.source)
        lines[#lines + 1] = "    - Fix the source issue above and re-run 'make install' to retry."
    elseif step_index == 2 then
        lines[#lines + 1] = "    - Ecosystem package installation did not finish."
        lines[#lines + 1] = "    - Re-run 'tam grow deps --apply' or check pacman/mirror state, then re-run 'make install'."
    elseif step_index == 3 then
        lines[#lines + 1] = "    - Cultivar build failed inside the staging workdir; the live system is untouched."
        lines[#lines + 1] = "    - Review the compiler output above, fix prerequisites if needed, and re-run 'make install'."
    elseif step_index == 4 then
        lines[#lines + 1] = "    - The scion transaction did not complete."
        lines[#lines + 1] = "    - Run 'tam grow transaction resume --root " .. plan.root .. "' to finish or roll back cleanly."
        if plan.active_scion then
            lines[#lines + 1] = "    - Or roll back to the previous scion with 'tam grow rollback --root " .. plan.root .. "'."
        end
    else
        lines[#lines + 1] = "    - Post-install verification reported problems."
        lines[#lines + 1] = "    - Inspect with 'tam grow verify --root " .. plan.root .. "' or roll back with 'tam grow rollback --root " .. plan.root .. "'."
    end
    return table.concat(lines, "\n") .. "\n"
end

local function install_missing_packages(plan, io_out)
    local missing = plan.missing_packages or {}
    if #missing == 0 then
        io_out:write("  All declared ecosystem packages are already installed.\n")
        return
    end
    assert(plan.root == "/", "installing Arch packages requires target root /")
    local argv
    if plan.source == "media" then
        local media = assert(plan.media, "--media DIR is required for media package installation")
        local pkg_dir = fs.join(media, "pkg")
        argv = { "/usr/bin/pacman", "-U", "--needed", "--noconfirm" }
        local files_in_dir = list_sorted(pkg_dir)
        for _, pkg in ipairs(missing) do
            local matched = nil
            for _, fname in ipairs(files_in_dir) do
                if fname:match("%.pkg%.tar%.") and not fname:match("%.sig$")
                    and fname:sub(1, #pkg + 1) == pkg .. "-" then
                    matched = fs.join(pkg_dir, fname)
                    break
                end
            end
            assert(matched, "offline media missing package archive for: " .. pkg)
            argv[#argv + 1] = matched
        end
    elseif plan.source == "local" then
        local pkg_url = plan.pkg_url or sources.default_pkg_url
        local conf = "/tmp/tam-grow-local-pacman.conf"
        assert(fs.write_file(conf, table.concat({
            "[options]",
            "Architecture = x86_64",
            "SigLevel = Required DatabaseOptional",
            "[core]",
            "Server = " .. pkg_url,
            "[extra]",
            "Server = " .. pkg_url,
            "",
        }, "\n")))
        argv = { "/usr/bin/pacman", "--config", conf, "-Sy", "--needed", "--noconfirm", "--" }
        for _, pkg in ipairs(missing) do argv[#argv + 1] = pkg end
    else
        argv = { "/usr/bin/pacman", "-S", "--needed", "--noconfirm", "--" }
        for _, pkg in ipairs(missing) do argv[#argv + 1] = pkg end
    end
    if C.geteuid() ~= 0 then table.insert(argv, 1, "/usr/bin/pkexec") end
    local res = proc.run(argv)
    assert(res.code == 0, ("pacman exited with status %d"):format(res.code))
end

function M.run_confirmed(plan, hooks, io_out)
    hooks = hooks or {}
    io_out = io_out or io.stdout

    local steps = {
        {
            name = "Fetch and verify pinned sources",
            fn = function()
                if hooks.fetch then
                    hooks.fetch(plan)
                    return
                end
                if plan.skip_fetch then
                    io_out:write("  Using existing local checkouts (--skip-fetch).\n")
                    return
                end
                local fetch_res = sources.fetch({
                    source = plan.source,
                    repos = plan.repos,
                    media = plan.media,
                    base_url = plan.base_url,
                    git_url = plan.git_url,
                    cultivar = plan.cultivar,
                    cultivar_ref = plan.cultivar_ref,
                })
                io_out:write(("  Fetched %d repositories for %s (%s).\n")
                    :format(fetch_res.repos_fetched, fetch_res.version, fetch_res.product:sub(1, 7)))
                local check_res = sources.check_sources({
                    source = plan.source,
                    repos = plan.repos,
                    cultivar_repo = plan.cultivar_repo,
                    cultivar = plan.cultivar,
                    cultivar_ref = plan.cultivar_ref,
                    media = plan.media,
                    base_url = plan.base_url,
                    git_url = plan.git_url,
                    pkg_url = plan.pkg_url,
                    verify_sigs = true,
                })
                io_out:write(("  Verified %d repositories and %d packages (%s).\n")
                    :format(check_res.repos_verified, check_res.packages_verified, check_res.source))
            end,
        },
        {
            name = "Install missing rootstock ecosystem packages",
            fn = function()
                if hooks.deps then
                    hooks.deps(plan)
                    return
                end
                -- Re-check missing packages after fetch so cultivar dependencies.json is used.
                if plan.root == "/" then
                    local checkout = build.cultivar_repo_path(plan.repos, plan.cultivar_repo)
                    if fs.exists(fs.join(checkout, ".git")) then
                        local ok_ref, product = pcall(build.resolve_cultivar_ref, checkout, plan.cultivar, plan.cultivar_ref)
                        if ok_ref then
                            local ok_deps, deps = pcall(preflight.cultivar_dependencies, checkout, product)
                            if ok_deps and deps then
                                plan.missing_packages = preflight.missing_pacman_packages(
                                    plan.root, plan.arch_packages, preflight.pane_packages(deps))
                            end
                        end
                    end
                end
                install_missing_packages(plan, io_out)
            end,
        },
        {
            name = "Build and stage Tamlinux cultivar",
            fn = function()
                if hooks.build then
                    return hooks.build(plan)
                end
                return build.build(plan.repos, plan.work, plan.grow_dir,
                    plan.cultivar_repo, plan.cultivar_ref, plan.cultivar,
                    { essential_only = plan.essential_only })
            end,
        },
        {
            name = "Apply verified scion transaction",
            fn = function()
                if hooks.apply then
                    hooks.apply(plan)
                    return
                end
                local work = assert(fs.realpath(plan.work))
                local stage = assert(fs.realpath(fs.join(work, "build")))
                local digest = fs.basename(stage)
                manifest.verified_stage(stage, digest)
                if plan.root ~= "/" then
                    transaction.run("install", { root = plan.root, stage = stage, digest = digest })
                elseif C.geteuid() ~= 0 then
                    local argv = { "/usr/bin/pkexec", "/usr/bin/luajit", "-E", plan.script,
                        "install", "--stage", stage, "--digest", digest, "--root", "/" }
                    local res = proc.run(argv)
                    assert(res.code == 0, ("privileged install exited with status %d"):format(res.code))
                else
                    local preview = transaction.run("preview", { root = "/", stage = stage, digest = digest })
                    local files = require("tam_grow.files")
                    files.tempdir("/root", "tam-grow-", function(operation)
                        local copy = fs.join(operation, digest)
                        build.clone_tree(stage, copy)
                        local plan_file = fs.join(operation, "plan.json")
                        files.write(plan_file, files.private, manifest.encode({ host = transaction.host(), target = preview }))
                        transaction.install_plan(plan_file)
                    end)
                end
            end,
        },
        {
            name = "Verify installed Tamlinux scion",
            fn = function()
                if hooks.verify then
                    hooks.verify(plan)
                    return
                end
                local problems = verify.verify_root(plan.root, plan.root == "/")
                assert(#problems == 0, "post-install verification failed:\n  " .. table.concat(problems, "\n  "))
                io_out:write("  Tamlinux scion verification passed.\n")
            end,
        },
    }

    for i, step in ipairs(steps) do
        io_out:write(("\n[%d/%d] %s...\n"):format(i, #steps, step.name))
        io_out:flush()
        local ok, err = pcall(step.fn)
        if not ok then
            local guidance = M.recovery_guidance(i, step.name, err, plan)
            error(guidance, 0)
        end
    end

    io_out:write("\n=== Tamlinux installation complete and verified ===\n")
    io_out:write("  Check installed version: /usr/bin/tam --version\n")
    io_out:write("  Verify desktop session:  /usr/bin/tamlinux/tam-desktop-test --workspace 8\n")
    io_out:flush()
    return true
end

function M.run(opts)
    opts = opts or {}
    local io_in = opts.io_in or io.stdin
    local io_out = opts.io_out or io.stdout

    local report = M.probe_system(opts)
    io_out:write(M.format_probes(report))
    io_out:flush()

    if report.rootstock == "void-runit" then
        error(preflight.void_runtime_problem, 0)
    end

    local detected = M.detect_sources(report, opts)
    local source_choice = M.choose_source(detected, opts, io_in, io_out)
    if not source_choice then
        io_out:write("Installation cancelled. No changes were made to the system.\n")
        io_out:flush()
        return { cancelled = true }
    end

    local plan = M.build_plan(report, source_choice, opts)
    io_out:write(M.format_preview(plan))
    io_out:flush()

    if opts.dry_run then
        io_out:write("Dry run complete. No changes were made to the system.\n")
        io_out:flush()
        return { cancelled = true, dry_run = true, plan = plan }
    end

    local confirmed = opts.yes == true or M.confirm("\nProceed with Tamlinux installation? [y/N]: ", io_in, io_out)
    if not confirmed then
        io_out:write("Installation cancelled. No changes were made to the system.\n")
        io_out:flush()
        return { cancelled = true, plan = plan }
    end

    M.run_confirmed(plan, opts.hooks, io_out)
    return { cancelled = false, installed = true, plan = plan }
end

return M
