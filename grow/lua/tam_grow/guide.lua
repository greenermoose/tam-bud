-- Guided Tamlinux installation from a tam-bud checkout.
local ffi = require("ffi")
local fs = require("tam.posix")
local json = require("tam.json")
local proc = require("tam.proc")
local build = require("tam_grow.build")
local elevate = require("tam_grow.elevate")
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

local function first_text(...)
    for i = 1, select("#", ...) do
        local value = select(i, ...)
        if type(value) == "string" and trim(value) ~= "" then return value end
    end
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
    local vendor = first_text(look and look.system and look.system.vendor,
        hw and hw.dmi and hw.dmi.sys_vendor,
        hw and hw.dmi and hw.dmi.board_vendor,
        read_line(fs.join(dmi_dir, "sys_vendor"))) or "unknown"
    local product = first_text(look and look.system and look.system.product,
        hw and hw.dmi and hw.dmi.product_name,
        read_line(fs.join(dmi_dir, "product_name"))) or "unknown"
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

    local container = opts.container
    if container == nil then
        container = preflight.detect_container(root, opts.env)
    elseif container == false then
        container = nil
    end

    local storage = container and {} or probe_storage(sysfs_root)
    local network = probe_network(sysfs_root)
    local apple = container and { is_apple = false, notes = {}, applesmc = false, kbd_backlight = false, broadcom_pci = {} }
        or probe_apple_hardware(sysfs_root, vendor, product)
    local diagnostics = preflight.hardware_diagnostics({
        root = root,
        sysfs_root = sysfs_root,
        container = container or false,
    })

    local rootstock = preflight.detect_rootstock(root)
    local build_problems = opts.build_problems
    if not build_problems then
        local ok_bp, bp = pcall(preflight.build_problems, build.environment, rootstock)
        build_problems = ok_bp and bp or { tostring(bp) }
    end
    local runtime_problems = opts.runtime_problems
    if not runtime_problems then
        local ok_rp, rp = pcall(preflight.runtime_problems, root)
        runtime_problems = ok_rp and rp or { tostring(rp) }
    end
    local missing_packages = opts.missing_packages
    local packages_pending = false
    if not missing_packages then
        local alpine = rootstock == "alpine-openrc"
        local void = rootstock == "void-runit"
        local gentoo = rootstock == "gentoo-openrc"
        local non_arch = alpine or void or gentoo
        local packages
        if opts.repos then
            local checkout = build.cultivar_repo_path(opts.repos, opts.cultivar_repo)
            if fs.exists(fs.join(checkout, ".git")) then
                local ok_ref, product_ref = pcall(build.resolve_cultivar_ref, checkout, opts.cultivar, opts.cultivar_ref)
                if ok_ref then
                    local ok_deps, deps = pcall(preflight.cultivar_dependencies, checkout, product_ref,
                        non_arch and rootstock or nil)
                    if ok_deps and deps then packages = non_arch and deps or preflight.pane_packages(deps) end
                end
            end
        end
        if alpine then
            -- Alpine has no built-in list. Wait for the fetched cultivar.
            local ok_miss, miss = pcall(preflight.missing_apk_packages, root, packages or {})
            packages_pending = not packages or not ok_miss
            missing_packages = ok_miss and miss or {}
        elseif void then
            -- Void has no built-in list. Wait for the fetched cultivar.
            local ok_miss, miss = pcall(preflight.missing_xbps_packages, root, packages or {})
            packages_pending = not packages or not ok_miss
            missing_packages = ok_miss and miss or {}
        elseif gentoo then
            -- Gentoo has no built-in list. Wait for the fetched cultivar.
            local ok_miss, miss = pcall(preflight.missing_portage_packages, root, packages or {})
            packages_pending = not packages or not ok_miss
            missing_packages = ok_miss and miss or {}
        else
            local ok_miss, miss = pcall(preflight.missing_pacman_packages, root, opts.arch_packages, packages)
            missing_packages = ok_miss and miss or {}
        end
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
        container = container,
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
        packages_pending = packages_pending,
        active_scion = active_scion,
    }
end

function M.format_probes(report)
    local lines = {
        "=== Tamlinux Guided Installation: System & Hardware Probes ===",
    }
    if report.container then
        lines[#lines + 1] = ("  Environment: container (%s); host hardware probes do not apply"):format(report.container)
        lines[#lines + 1] = ("  Rootstock:   %s (target root: %s, arch: %s)"):format(report.os_name, report.root, report.arch)
    else
        lines[#lines + 1] = ("  Computer:  %s %s (%s)"):format(report.vendor, report.product, report.arch)
        lines[#lines + 1] = ("  CPU:       %s"):format(report.cpu)
        lines[#lines + 1] = ("  Rootstock: %s (target root: %s)"):format(report.os_name, report.root)

        if #report.storage == 0 then
            lines[#lines + 1] = "  Storage:   none detected (check SATA/NVMe cable or live media)"
        else
            for i, dev in ipairs(report.storage) do
                local label = i == 1 and "  Storage:   " or "             "
                lines[#lines + 1] = ("%s/dev/%s — %s (%.1f GiB, %s%s)")
                    :format(label, dev.name, dev.model, dev.gib, dev.kind, dev.removable and ", removable" or "")
            end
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

    if not report.container and report.apple and report.apple.is_apple and #report.apple.notes > 0 then
        lines[#lines + 1] = "  Mac hardware notes:"
        for _, note in ipairs(report.apple.notes) do
            lines[#lines + 1] = "    - " .. note
        end
    end

    if not report.container and report.diagnostics and #report.diagnostics.findings > 0 then
        local formatted = preflight.format_hardware_diagnostics(report.diagnostics)
        if formatted then lines[#lines + 1] = formatted end
    end

    if #report.build_problems == 0 then
        lines[#lines + 1] = "  Build tools:      ready"
    else
        lines[#lines + 1] = ("  Build tools:      %d missing (%s)")
            :format(#report.build_problems, table.concat(report.build_problems, "; ", 1, math.min(#report.build_problems, 4)))
    end

    local label = report.rootstock == "alpine-openrc" and "Alpine packages: "
        or (report.rootstock == "void-runit" and "Void packages:   "
        or (report.rootstock == "gentoo-openrc" and "Gentoo packages: " or "Arch packages:   "))
    if report.packages_pending then
        lines[#lines + 1] = "  " .. label .. " checked after the sources are fetched"
    elseif #report.missing_packages == 0 then
        lines[#lines + 1] = "  " .. label .. " all declared ecosystem packages installed"
    else
        lines[#lines + 1] = ("  %s %d missing (%s%s)")
            :format(label, #report.missing_packages,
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
    local mirrors = report.rootstock == "alpine-openrc" and "Alpine"
        or (report.rootstock == "void-runit" and "Void"
        or (report.rootstock == "gentoo-openrc" and "Gentoo" or "Arch"))
    local suffix = report.rootstock == "gentoo-openrc" and " (or configured --pkg-url mirror)" or ""
    local undecided = nil
    for _, iface in ipairs(report.network or {}) do
        if iface.state == "up" then
            return true, ("public GitHub & %s mirrors%s via %s (%s)"):format(mirrors, suffix, iface.name, iface.kind)
        elseif iface.state == "unknown" and not undecided then
            undecided = iface
        end
    end
    if undecided then
        return true, ("public GitHub & %s mirrors%s via %s (%s, state unknown; will try)"):format(mirrors,
            suffix, undecided.name, undecided.kind)
    end
    return false, "no active network interface detected"
end

function M.detect_sources(report, opts)
    opts = opts or {}
    local internet_only = report.rootstock == "alpine-openrc" or report.rootstock == "void-runit"
        or report.rootstock == "gentoo-openrc"
    local local_ok, local_detail
    if internet_only then
        local_ok, local_detail = false, "carries Arch packages only"
    elseif opts.probe_local then
        local_ok, local_detail = opts.probe_local()
    else
        local_ok, local_detail = default_probe_local(opts)
    end
    local media_ok, media_detail, media_dir
    if internet_only then
        media_ok, media_detail = false, "carries Arch packages only"
    elseif opts.probe_media then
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
        container = report.container,
        rootstock = report.rootstock,
        packages_pending = report.packages_pending,
        source = source_choice.id,
        source_detail = source_choice.detail,
        media = source_choice.media or opts.media,
        repos = opts.repos or "..",
        work = opts.work or "/tmp/tam-bud-grow",
        root = report.root or opts.root or "/",
        cultivar = opts.cultivar or "Newport Beauty",
        cultivar_repo = opts.cultivar_repo,
        cultivar_ref = opts.cultivar_ref or "HEAD",
        base_url = opts.base_url,
        git_url = opts.git_url,
        pkg_url = opts.pkg_url,
        arch_packages = opts.arch_packages,
        grow_dir = opts.grow_dir,
        script = opts.script,
        build_user = opts.build_user,
        jobs = opts.jobs,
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
    if plan.build_user and trim(plan.build_user) ~= "" then
        lines[#lines + 1] = ("  Build user:    %s (runs fetch, build, and verify)"):format(trim(plan.build_user))
    end
    if plan.pkg_url and trim(plan.pkg_url) ~= "" then
        lines[#lines + 1] = ("  Mirror:        %s"):format(trim(plan.pkg_url))
    end
    if plan.jobs ~= nil then
        lines[#lines + 1] = ("  Build jobs:    %d"):format(tonumber(plan.jobs))
    end

    local alpine = plan.rootstock == "alpine-openrc"
    local void = plan.rootstock == "void-runit"
    local gentoo = plan.rootstock == "gentoo-openrc"
    local non_arch = alpine or void or gentoo
    local distro = alpine and "Alpine" or (void and "Void" or (gentoo and "Gentoo" or "Arch"))
    if plan.packages_pending then
        lines[#lines + 1] = ("  Packages to install: the cultivar's %s packages, listed after the sources are fetched"):format(distro)
    elseif #plan.missing_packages > 0 then
        lines[#lines + 1] = ("  Packages to install (%d): %s"):format(#plan.missing_packages, table.concat(plan.missing_packages, " "))
    else
        lines[#lines + 1] = "  Packages to install: none (all declared " .. distro .. " ecosystem packages present)"
    end

    lines[#lines + 1] = "  Proposed system changes:"
    lines[#lines + 1] = "    - Stage versioned cultivar tree under /usr/lib/tamlinux/versions/<digest>"
    lines[#lines + 1] = "    - Point /usr/lib/tamlinux/current, /usr/bin/tam, /usr/bin/tamlinux, and /usr/share/doc/tamlinux to the new scion"
    lines[#lines + 1] = "    - Install /etc/profile.d/tamlinux.sh and " .. (non_arch and "shared desktop files" or "native systemd user session units")
    if alpine then lines[#lines + 1] = "    - Show the Tamlinux welcome before and after login, unless you have changed /etc/issue or /etc/motd" end
    if void or gentoo then lines[#lines + 1] = "    - Show the Tamlinux welcome at the login prompt, unless you have changed /etc/issue" end

    if plan.active_scion then
        lines[#lines + 1] = ("  Recovery point: active scion Tamlinux %s (%s) — roll back anytime with 'tam grow rollback --apply'")
            :format(plan.active_scion.version, plan.active_scion.digest:sub(1, 12))
    elseif plan.container then
        lines[#lines + 1] = ("  Recovery point: container (%s) — remove the container to undo, or run 'tam grow uninstall --apply'")
            :format(plan.container)
    elseif alpine then
        lines[#lines + 1] = "  Recovery point: Alpine without Tamlinux. Undo with 'tam grow uninstall --apply'. Installed packages stay."
    elseif void then
        lines[#lines + 1] = "  Recovery point: Void without Tamlinux. Undo with 'tam grow uninstall --apply'. Installed packages stay."
    elseif gentoo then
        lines[#lines + 1] = "  Recovery point: Gentoo without Tamlinux. Undo with 'tam grow uninstall --apply'. Installed packages stay."
    else
        lines[#lines + 1] = "  Recovery point: bare Arch rootstock (no active scion) — create a Snapper snapshot first if desired; undo with 'tam chop' or 'tam grow uninstall --apply'"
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
    -- The live system changes only with --apply.
    local root = plan.root == "/" and "/ --apply" or plan.root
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
        if plan.rootstock == "alpine-openrc" then
            lines[#lines + 1] = "    - Check that /etc/apk/repositories lists main and community for this release, run 'apk update', then re-run 'make install'."
        elseif plan.rootstock == "void-runit" then
            lines[#lines + 1] = "    - Check XBPS repositories and run 'xbps-install -S', then re-run 'make install'."
        elseif plan.rootstock == "gentoo-openrc" then
            lines[#lines + 1] = "    - Check the Portage binary host (or ask the mirror operator to replenish missing files in --pkg-url), run 'emerge --sync' if using upstream mirrors, then re-run 'make install'."
        else
            lines[#lines + 1] = "    - Re-run 'tam grow deps --apply' or check pacman/mirror state, then re-run 'make install'."
        end
    elseif step_index == 3 then
        lines[#lines + 1] = "    - Cultivar build failed inside the staging workdir; the live system is untouched."
        lines[#lines + 1] = "    - Review the compiler output above, fix prerequisites if needed, and re-run 'make install'."
    elseif step_index == 4 then
        lines[#lines + 1] = "    - The scion transaction did not complete."
        -- tam itself may not be installed yet.
        local grow = ("%s -E %s"):format(preflight.lua_command(plan.root), plan.script or "grow/main.lua")
        lines[#lines + 1] = "    - If the installation was interrupted partway, finish it with '" .. grow .. " resume --root " .. root .. "'."
        lines[#lines + 1] = "    - Or undo it with '" .. grow .. " rollback --root " .. root .. "'."
    else
        lines[#lines + 1] = "    - Post-install verification reported problems."
        lines[#lines + 1] = "    - Inspect with 'tam grow verify --root " .. plan.root .. "' or roll back with 'tam grow rollback --root " .. root .. "'."
    end
    return table.concat(lines, "\n") .. "\n"
end

local function runuser_command()
    return fs.is_file("/usr/bin/runuser") and "/usr/bin/runuser" or "/sbin/runuser"
end

local function nearest_existing_path(path)
    local cur = fs.abspath(path)
    while cur and cur ~= "" and not fs.exists(cur) do
        local parent = fs.dirname(cur)
        if parent == cur then break end
        cur = parent
    end
    return cur
end

function M.lookup_build_user(name, opts)
    opts = opts or {}
    if type(name) ~= "string" then
        error("invalid --build-user name: " .. tostring(name), 0)
    end
    name = trim(name)
    if name == "" or name:find("[%z%s/]") or name:sub(1, 1) == "-" then
        error("invalid --build-user name: " .. name, 0)
    end
    local user
    if opts.lookup_user then
        user = opts.lookup_user(name)
    else
        local runner = opts.run_cmd or proc.run
        local res = runner({ "/usr/bin/getent", "passwd", name }, { env = base_env, capture = true })
        if res.code == 0 and res.stdout then
            local uname, uid, gid, home = res.stdout:match("^([^:]+):[^:]*:(%d+):(%d+):[^:]*:([^:]*):")
            if uname and uid and gid then
                user = { name = uname, uid = tonumber(uid), gid = tonumber(gid), home = home }
            end
        end
    end
    if not user then
        error("unknown build user: " .. name, 0)
    end
    if user.uid == 0 or user.name == "root" then
        error("--build-user must be a regular user, not root", 0)
    end
    if not user.home or user.home == "" then
        error("build user '" .. user.name .. "' has no home directory", 0)
    end
    return user
end

local function check_user_writable(user, path, label, opts)
    local abs = fs.abspath(path)
    local target = nearest_existing_path(abs)
    if not target or not fs.is_dir(target) then
        error(("build user '%s' cannot write to %s: %s"):format(user.name, label, abs), 0)
    end
    if opts and opts.check_writable then
        local ok, reason = opts.check_writable(user, target, label)
        if not ok then
            error(reason or ("build user '" .. user.name .. "' cannot write to " .. label .. ": " .. abs), 0)
        end
        return
    end
    local runner = (opts and opts.run_cmd) or proc.run
    assert(opts and opts.run_cmd or fs.is_file(runuser_command()),
        "guided installation needs runuser (Alpine: apk add util-linux-login; Void: xbps-install -Sy util-linux; Gentoo: emerge sys-apps/util-linux)")
    local res = runner({ runuser_command(), "-u", user.name, "--", "/usr/bin/test", "-w", target, "-a", "-x", target },
        { env = base_env, capture = true })
    if res.code ~= 0 then
        error(("build user '%s' cannot write to %s: %s"):format(user.name, label, abs), 0)
    end
end

function M.validate_build_user(plan, opts)
    opts = opts or {}
    local euid = opts.euid ~= nil and opts.euid or tonumber(C.geteuid())
    local raw = plan.build_user and trim(plan.build_user) or ""
    if (plan.rootstock == "alpine-openrc" or plan.rootstock == "void-runit"
        or plan.rootstock == "gentoo-openrc") and plan.root == "/" and euid ~= 0 then
        local distro = plan.rootstock == "void-runit" and "Void"
            or (plan.rootstock == "gentoo-openrc" and "Gentoo" or "Alpine")
        error(("on %s, run the guided installation as root with a regular build user: make install BUILD_USER=NAME"):format(distro), 0)
    end
    if euid == 0 then
        if raw == "" then
            error("guided installation as root requires --build-user NAME (or BUILD_USER=NAME with make install) so fetch, build, and verify run as a regular user; alternatively, run as a regular user with pkexec", 0)
        end
        local user = M.lookup_build_user(raw, opts)
        check_user_writable(user, plan.repos, "source directory", opts)
        check_user_writable(user, plan.work, "work directory", opts)
        return user
    end
    if raw ~= "" then
        error("--build-user can only be used when running guided installation as root", 0)
    end
    return nil
end

local function run_as_build_user(user, plan, grow_args, opts, capture)
    local script = assert(plan.script, "Grow script path is required to run as build user")
    local argv = {
        runuser_command(), "-u", user.name, "--",
        "/usr/bin/env",
        "HOME=" .. user.home,
        "USER=" .. user.name,
        "LOGNAME=" .. user.name,
        "PATH=/usr/bin:/bin",
        "LC_ALL=C.UTF-8",
        preflight.lua_command(plan.rootstock and plan.root or "/"), "-E", script,
    }
    for _, item in ipairs(grow_args) do argv[#argv + 1] = item end
    local env = {
        PATH = "/usr/bin:/bin",
        LC_ALL = "C.UTF-8",
        HOME = user.home,
        USER = user.name,
        LOGNAME = user.name,
    }
    local runner = (opts and opts.run_cmd) or proc.run
    local res = runner(argv, { env = env, capture = capture })
    if res.code ~= 0 then
        local detail = capture and trim(res.stderr) or ""
        error(("command as build user '%s' exited with status %d%s"):format(
            user.name, res.code, detail ~= "" and ": " .. detail or ""), 0)
    end
    return res
end

-- Git refuses to let root read the build user's clones. Trusting them with
-- safe.directory would let their Git configuration run commands as root, so
-- ask for the package list as the build user and check every name.
local function missing_packages_as_build_user(user, plan, opts)
    local args = {
        "deps", "--json", "--root", plan.root, "--repos", fs.abspath(plan.repos),
        "--cultivar", plan.cultivar, "--cultivar-ref", plan.cultivar_ref,
    }
    if plan.cultivar_repo then args[#args + 1] = "--cultivar-repo"; args[#args + 1] = plan.cultivar_repo end
    local res = run_as_build_user(user, plan, args, opts, true)
    local ok, data = pcall(json.decode, res.stdout)
    if not ok or type(data) ~= "table" or type(data.missing) ~= "table" then
        error("could not read the cultivar's package list", 0)
    end
    local atom_pattern = plan.rootstock == "gentoo-openrc"
        and "^[%w_][%w+._-]*/[%w_][%w+._-]*$"
        or "^[%w@_+][%w@._+-]*$"
    for _, name in ipairs(data.missing) do
        if type(name) ~= "string" or not name:match(atom_pattern) then
            error("invalid package name in the cultivar's package list: " .. tostring(name), 0)
        end
    end
    return data.missing
end

local function install_missing_packages(plan, io_out, opts)
    local missing = plan.missing_packages or {}
    if #missing == 0 then
        io_out:write("  All declared ecosystem packages are already installed.\n")
        return
    end
    assert(plan.root == "/", "installing packages requires target root /")
    io_out:write(("  Installing %d packages: %s\n"):format(#missing, table.concat(missing, " ")))
    local argv
    if plan.rootstock == "alpine-openrc" then
        assert(plan.source == "internet", "Alpine packages come from the Internet source only")
        argv = sources.site_words(plan.rootstock, plan.pkg_url)
        for _, word in ipairs({ "/sbin/apk", "add", "--" }) do argv[#argv + 1] = word end
        for _, pkg in ipairs(missing) do argv[#argv + 1] = pkg end
    elseif plan.rootstock == "void-runit" then
        assert(plan.source == "internet", "Void packages come from the Internet source only")
        argv = sources.site_words(plan.rootstock, plan.pkg_url)
        for _, word in ipairs({ "/usr/bin/xbps-install", "-Sy", "--" }) do argv[#argv + 1] = word end
        for _, pkg in ipairs(missing) do argv[#argv + 1] = pkg end
    elseif plan.rootstock == "gentoo-openrc" then
        assert(plan.source == "internet", "Gentoo packages come from the Internet source (with optional --pkg-url mirror) only")
        if plan.pkg_url and trim(plan.pkg_url) ~= "" then
            local mirror = sources.validate_gentoo_mirror_url(plan.pkg_url)
            argv = sources.gentoo_emerge(mirror)
            for _, word in ipairs({ "--noreplace", "--getbinpkg", "--binpkg-respect-use=y", "--autounmask=n", "--" }) do
                argv[#argv + 1] = word
            end
        else
            argv = { "/usr/bin/emerge", "--noreplace", "--getbinpkg", "--binpkg-respect-use=y", "--autounmask=n", "--" }
        end
        for _, pkg in ipairs(missing) do argv[#argv + 1] = pkg end
    elseif plan.source == "media" then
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
        argv = sources.site_words(plan.rootstock, plan.pkg_url)
        for _, word in ipairs({ "/usr/bin/pacman", "-S", "--needed", "--noconfirm", "--" }) do argv[#argv + 1] = word end
        for _, pkg in ipairs(missing) do argv[#argv + 1] = pkg end
    end
    local euid = (opts and opts.euid ~= nil) and opts.euid or tonumber(C.geteuid())
    if euid ~= 0 then table.insert(argv, 1, "/usr/bin/pkexec") end
    local runner = (opts and opts.run_cmd) or elevate.run
    local res = runner(argv)
    assert(res.code == 0, ("%s exited with status %d"):format(
        plan.rootstock == "alpine-openrc" and "apk"
            or (plan.rootstock == "void-runit" and "xbps-install"
            or (plan.rootstock == "gentoo-openrc" and "emerge" or "pacman")), res.code))
end

function M.run_confirmed(plan, hooks, io_out, opts)
    hooks = hooks or {}
    opts = opts or {}
    io_out = io_out or io.stdout
    local euid = opts.euid ~= nil and opts.euid or tonumber(C.geteuid())
    local build_user = M.validate_build_user(plan, opts)

    local steps = {
        {
            name = "Fetch and verify pinned sources",
            fn = function()
                if hooks.fetch then
                    hooks.fetch(plan, build_user)
                    return
                end
                if plan.skip_fetch then
                    io_out:write("  Using existing local checkouts (--skip-fetch).\n")
                    return
                end
                if build_user then
                    local fetch_args = {
                        "fetch", "--source", plan.source, "--repos", fs.abspath(plan.repos),
                        "--cultivar", plan.cultivar, "--cultivar-ref", plan.cultivar_ref,
                    }
                    if plan.media then fetch_args[#fetch_args + 1] = "--media"; fetch_args[#fetch_args + 1] = plan.media end
                    if plan.base_url then fetch_args[#fetch_args + 1] = "--base-url"; fetch_args[#fetch_args + 1] = plan.base_url end
                    if plan.git_url then fetch_args[#fetch_args + 1] = "--git-url"; fetch_args[#fetch_args + 1] = plan.git_url end
                    run_as_build_user(build_user, plan, fetch_args, opts)

                    local check_args = {
                        "check-sources", "--source", plan.source, "--repos", fs.abspath(plan.repos),
                        "--cultivar", plan.cultivar, "--cultivar-ref", plan.cultivar_ref,
                    }
                    if plan.cultivar_repo then check_args[#check_args + 1] = "--cultivar-repo"; check_args[#check_args + 1] = plan.cultivar_repo end
                    if plan.media then check_args[#check_args + 1] = "--media"; check_args[#check_args + 1] = plan.media end
                    if plan.base_url then check_args[#check_args + 1] = "--base-url"; check_args[#check_args + 1] = plan.base_url end
                    if plan.git_url then check_args[#check_args + 1] = "--git-url"; check_args[#check_args + 1] = plan.git_url end
                    if plan.pkg_url then check_args[#check_args + 1] = "--pkg-url"; check_args[#check_args + 1] = plan.pkg_url end
                    run_as_build_user(build_user, plan, check_args, opts)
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
                    hooks.deps(plan, build_user)
                    return
                end
                -- Re-check missing packages after fetch so cultivar dependencies.json is used.
                local alpine = plan.rootstock == "alpine-openrc"
                local void = plan.rootstock == "void-runit"
                local gentoo = plan.rootstock == "gentoo-openrc"
                if build_user and (alpine or void or gentoo or plan.root == "/") then
                    plan.missing_packages = missing_packages_as_build_user(build_user, plan, opts)
                elseif alpine then
                    local checkout = build.cultivar_repo_path(plan.repos, plan.cultivar_repo)
                    local product = build.resolve_cultivar_ref(checkout, plan.cultivar, plan.cultivar_ref)
                    local deps = assert(preflight.cultivar_dependencies(checkout, product, plan.rootstock),
                        "the cultivar declares no Alpine packages")
                    plan.missing_packages = preflight.missing_apk_packages(plan.root, deps)
                elseif void then
                    local checkout = build.cultivar_repo_path(plan.repos, plan.cultivar_repo)
                    local product = build.resolve_cultivar_ref(checkout, plan.cultivar, plan.cultivar_ref)
                    local deps = assert(preflight.cultivar_dependencies(checkout, product, plan.rootstock),
                        "the cultivar declares no Void packages")
                    plan.missing_packages = preflight.missing_xbps_packages(plan.root, deps)
                elseif gentoo then
                    local checkout = build.cultivar_repo_path(plan.repos, plan.cultivar_repo)
                    local product = build.resolve_cultivar_ref(checkout, plan.cultivar, plan.cultivar_ref)
                    local deps = assert(preflight.cultivar_dependencies(checkout, product, plan.rootstock),
                        "the cultivar declares no Gentoo packages")
                    plan.missing_packages = preflight.missing_portage_packages(plan.root, deps)
                elseif plan.root == "/" then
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
                install_missing_packages(plan, io_out, opts)
            end,
        },
        {
            name = "Build and stage Tamlinux cultivar",
            fn = function()
                if hooks.build then
                    return hooks.build(plan, build_user)
                end
                if build_user then
                    local build_args = {
                        "build", "--repos", fs.abspath(plan.repos), "--work", fs.abspath(plan.work),
                        "--cultivar", plan.cultivar, "--cultivar-ref", plan.cultivar_ref,
                    }
                    if plan.cultivar_repo then build_args[#build_args + 1] = "--cultivar-repo"; build_args[#build_args + 1] = plan.cultivar_repo end
                    if plan.essential_only then build_args[#build_args + 1] = "--essential-only" end
                    if plan.jobs ~= nil then build_args[#build_args + 1] = "--jobs"; build_args[#build_args + 1] = tostring(plan.jobs) end
                    run_as_build_user(build_user, plan, build_args, opts)
                    return
                end
                return build.build(plan.repos, plan.work, plan.grow_dir,
                    plan.cultivar_repo, plan.cultivar_ref, plan.cultivar,
                    { essential_only = plan.essential_only, jobs = plan.jobs })
            end,
        },
        {
            name = "Apply verified scion transaction",
            fn = function()
                if hooks.apply then
                    hooks.apply(plan, build_user)
                    return
                end
                local work = assert(fs.realpath(plan.work))
                local stage = assert(fs.realpath(fs.join(work, "build")))
                local digest = fs.basename(stage)
                manifest.verified_stage(stage, digest)
                if plan.root ~= "/" then
                    transaction.run("install", { root = plan.root, stage = stage, digest = digest })
                elseif euid ~= 0 then
                    local argv = { "/usr/bin/pkexec", preflight.lua_command(plan.root), "-E", plan.script,
                        "install", "--stage", stage, "--digest", digest, "--root", "/" }
                    local runner = opts.run_cmd or elevate.run
                    local res = runner(argv)
                    assert(res.code == 0, ("privileged install exited with status %d"):format(res.code))
                else
                    require("tam_grow.main").install_live_stage(stage, digest)
                end
            end,
        },
        {
            name = "Verify installed Tamlinux scion",
            fn = function()
                if hooks.verify then
                    hooks.verify(plan, build_user)
                    return
                end
                if build_user then
                    run_as_build_user(build_user, plan, { "verify", "--root", plan.root }, opts)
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
    io_out:write("  Read installation help:  /usr/bin/tam grow help\n")
    if plan.container then
        io_out:write("  Inspect environment:     /usr/bin/tam look --pipe\n")
    else
        io_out:write("  Verify desktop session:  /usr/bin/tamlinux/tam-desktop-test --workspace 8\n")
    end
    if plan.rootstock == "alpine-openrc" and not plan.container then
        local commands = preflight.openrc_service_commands(plan.root)
        if #commands > 0 then
            io_out:write("\nBefore the first desktop, turn on its services as root:\n  ", table.concat(commands, "\n  "), "\n")
        end
        local network = preflight.openrc_network_commands(plan.root)
        if not network then
            io_out:write("\nThe network menu needs NetworkManager. /etc/network/interfaces has settings of its own,\n"
                .. "so run tam grow help alpine before you turn it on.\n")
        elseif #network > 0 then
            io_out:write("\nFor the network menu and Wi-Fi, let NetworkManager run every connection. As root, on the\n"
                .. "computer itself (SSH can drop for a moment), with your user name in place of NAME:\n  addgroup NAME plugdev\n  ",
                table.concat(network, "\n  "), "\n")
        end
        io_out:write("\nThen log in on a text console as a regular user and run tam-desktop.\n")
    elseif plan.rootstock == "void-runit" and not plan.container then
        local commands = preflight.runit_service_commands(plan.root)
        if #commands > 0 then
            io_out:write("\nBefore the first desktop, enable its runit services as root:\n  ", table.concat(commands, "\n  "), "\n")
        end
        local network, revert = preflight.runit_network_commands(plan.root)
        if not network then
            io_out:write("\nThe network menu needs NetworkManager, but ", revert, ",\n"
                .. "so run tam grow help void before you turn it on.\n")
        elseif #network > 0 then
            io_out:write("\nFor the network menu and Wi-Fi, let NetworkManager run every connection. As root, on the\n"
                .. "computer itself (SSH can drop for a moment), with your user name in place of NAME:\n  usermod -aG network NAME\n  ",
                table.concat(network, "\n  "),
                "\nTo go back to the network services you have now:\n  ", table.concat(revert, "\n  "), "\n")
        end
        -- udevd was running before Grow installed elogind's seat rules, so the
        -- graphics card has no seat tag until the next start (K87, Slice 14).
        io_out:write("\nThen restart the computer, so that the graphics card joins the desktop seat.\n"
            .. "Without a restart, tam-desktop stops with \"cannot take GPU\".\n"
            .. "After the restart, log in on a text console as a regular user and run tam-desktop.\n")
    elseif plan.rootstock == "gentoo-openrc" and not plan.container then
        local commands = preflight.gentoo_openrc_service_commands(plan.root)
        if #commands > 0 then
            io_out:write("\nBefore the first desktop, turn on its OpenRC services as root:\n  ", table.concat(commands, "\n  "), "\n")
        end
        local network, revert = preflight.gentoo_network_commands(plan.root)
        if not network then
            io_out:write("\nThe network menu needs NetworkManager, but ", revert, ",\n"
                .. "so run tam grow help gentoo before you turn it on.\n")
        elseif #network > 0 then
            io_out:write("\nFor the network menu and Wi-Fi, let NetworkManager run every connection. As root, on the\n"
                .. "computer itself (SSH can drop for a moment), with your user name in place of NAME:\n  usermod -aG plugdev NAME\n  ",
                table.concat(network, "\n  "),
                "\nTo go back to the network services you have now:\n  ", table.concat(revert, "\n  "), "\n")
        end
        io_out:write("\nSo that the brightness keys work, run this as root, with your user name in place of NAME:\n"
            .. "  usermod -aG video NAME\n")
        io_out:write("\nThen restart the computer so newly installed udev and seat rules take effect.\n"
            .. "After the restart, log in on a text console as a regular user and run tam-desktop.\n")
    end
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

    local detected = M.detect_sources(report, opts)
    local source_choice = M.choose_source(detected, opts, io_in, io_out)
    if source_choice and (report.rootstock == "alpine-openrc" or report.rootstock == "void-runit"
        or report.rootstock == "gentoo-openrc") and source_choice.id ~= "internet" then
        local distro = report.rootstock == "void-runit" and "Void"
            or (report.rootstock == "gentoo-openrc" and "Gentoo" or "Alpine")
        local suffix = report.rootstock == "gentoo-openrc" and " (with optional --pkg-url for a Gentoo mirror)" or ""
        error(("the %s source carries Arch packages only; on %s use --source internet%s"):format(source_choice.id, distro, suffix), 0)
    end
    if not source_choice then
        io_out:write("Installation cancelled. No changes were made to the system.\n")
        io_out:flush()
        return { cancelled = true }
    end
    if source_choice.id == "internet" and opts.pkg_url and trim(opts.pkg_url) ~= "" then
        sources.validate_gentoo_mirror_url(opts.pkg_url)
    end
    if opts.jobs ~= nil then
        opts.jobs = build.resolve_jobs(opts.jobs)
    end

    local plan = M.build_plan(report, source_choice, opts)
    io_out:write(M.format_preview(plan))
    io_out:flush()

    if opts.dry_run then
        io_out:write("Dry run complete. No changes were made to the system.\n")
        io_out:flush()
        return { cancelled = true, dry_run = true, plan = plan }
    end

    M.validate_build_user(plan, opts)

    local confirmed = opts.yes == true or M.confirm("\nProceed with Tamlinux installation? [y/N]: ", io_in, io_out)
    if not confirmed then
        io_out:write("Installation cancelled. No changes were made to the system.\n")
        io_out:flush()
        return { cancelled = true, plan = plan }
    end

    M.run_confirmed(plan, opts.hooks, io_out, opts)
    return { cancelled = false, installed = true, plan = plan }
end

return M
