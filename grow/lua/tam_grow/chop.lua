-- Plan and execute a stump cut back to a bare Arch rootstock.
local ffi = require("ffi")
local fs = require("tam.posix")
local json = require("tam.json")
local proc = require("tam.proc")
local files = require("tam_grow.files")
local preflight = require("tam_grow.preflight")
local transaction = require("tam_grow.transaction")

local M = {}
local C = ffi.C
local protected = {
    "base", "bash", "coreutils", "filesystem", "glibc", "openssh", "pacman", "systemd",
    "b43-firmware", "broadcom-wl", "broadcom-wl-dkms",
}
local kernels = { "linux", "linux-hardened", "linux-lts", "linux-zen" }
local archive_paths = {
    ".config/tamlinux", ".config/xdg-terminals.list", ".config/chromium-flags.conf",
    ".config/autostart", ".config/bash/tamlinux", ".local/state/tamlinux",
}
local executable = tonumber("755", 8)
local environment = { PATH = "/usr/bin:/bin", LC_ALL = "C.UTF-8", GIT_NO_LAZY_FETCH = "1" }

local function trim(text)
    return (text:match("^%s*(.-)%s*$"))
end

local function command(argv, check, env)
    return proc.run(argv, { capture = true, check = check, env = env or environment })
end

local function sorted_keys(map)
    local keys = {}
    for key in pairs(map) do keys[#keys + 1] = key end
    table.sort(keys)
    return keys
end

function M.parse_pacman_desc(text)
    local info = { depends = json.array(), provides = json.array() }
    local section
    for raw in (text .. "\n"):gmatch("(.-)\n") do
        local line = trim(raw)
        if line == "" then section = nil
        elseif line:match("^%%.*%%$") then section = line
        elseif section == "%NAME%" then info.name = line
        elseif section == "%DEPENDS%" or section == "%PROVIDES%" then
            local value = trim(line:match("^[^:<>=]*"))
            local field = section == "%DEPENDS%" and info.depends or info.provides
            if value ~= "" then field[#field + 1] = value end
        end
    end
    if info.name then return info end
end

function M.read_local_pacman_db(dbpath)
    local local_db = fs.join(dbpath, "local")
    assert(fs.is_dir(local_db), "Pacman local database not found at " .. local_db)
    local packages = {}
    for _, name in ipairs(assert(fs.listdir(local_db))) do
        local path = fs.join(local_db, name)
        local desc = fs.join(path, "desc")
        if fs.is_dir(path) and fs.is_file(desc) then
            local info = M.parse_pacman_desc(assert(fs.read_file(desc)))
            if info then
                info.dir = path
                packages[info.name] = info
            end
        end
    end
    assert(next(packages), "Pacman local database at " .. local_db .. " has no packages")
    return packages
end

function M.transitive_keep_set(installed, seeds)
    local providers, queue, keep = {}, {}, {}
    for name, info in pairs(installed) do
        for _, provider in ipairs(info.provides) do
            local candidates = providers[provider] or {}
            candidates[#candidates + 1] = name
            providers[provider] = candidates
        end
        if seeds[name] then queue[#queue + 1] = name end
    end
    while #queue > 0 do
        local current = table.remove(queue)
        if not keep[current] then
            keep[current] = true
            for _, dependency in ipairs(installed[current].depends) do
                if installed[dependency] then
                    if not keep[dependency] then queue[#queue + 1] = dependency end
                else
                    for _, provider in ipairs(providers[dependency] or {}) do
                        if not keep[provider] then queue[#queue + 1] = provider end
                    end
                end
            end
        end
    end
    return keep
end

function M.check_safety_floor(installed, keep)
    local blocked, available, kernel_kept = {}, {}, false
    for _, package in ipairs(protected) do
        if installed[package] and not keep[package] then blocked[#blocked + 1] = package end
    end
    for _, package in ipairs(kernels) do
        if installed[package] then
            available[#available + 1] = package
            if keep[package] then kernel_kept = true end
        end
    end
    if not kernel_kept then
        for _, package in ipairs(available) do blocked[#blocked + 1] = package end
    end
    assert(#blocked == 0, "refusing to remove protected rootstock packages: " .. table.concat(blocked, ", "))
end

local function graphical_sessions()
    local graphical = json.array()
    if not fs.is_file("/usr/bin/loginctl") then return graphical end
    local result = command({ "/usr/bin/loginctl", "--no-pager", "list-sessions", "--no-legend" })
    if result.code ~= 0 then return graphical end
    for line in result.stdout:gmatch("[^\n]+") do
        local id = line:match("^%s*(%S+)")
        if id then
            local kind = trim(command({ "/usr/bin/loginctl", "--no-pager", "show-session", "-p", "Type",
                "--value", "--", id }).stdout)
            if kind ~= "" and kind ~= "tty" and kind ~= "unspecified" then
                graphical[#graphical + 1] = { id = id, type = kind }
            end
        end
    end
    return graphical
end

local function passwd_home(account)
    assert(not account:find("%z") and account:sub(1, 1) ~= "-", "Invalid user identity")
    local entry = command({ "/usr/bin/getent", "passwd", account }, true).stdout
    local uid, gid, home = entry:match("^[^:]*:[^:]*:(%d+):(%d+):[^:]*:([^:]+):")
    assert(home, "Cannot resolve user home")
    return home, tonumber(uid), tonumber(gid)
end

function M.resolve_user_home(explicit)
    if explicit then return fs.realpath(explicit) or fs.abspath(explicit) end
    for _, name in ipairs({ "PKEXEC_UID", "SUDO_UID" }) do
        local value = os.getenv(name)
        if value and value:match("^%d+$") and tonumber(value) ~= 0 then return passwd_home(value) end
    end
    local user = os.getenv("SUDO_USER")
    if user and user ~= "" and user ~= "root" then return passwd_home(user) end
    local home = os.getenv("HOME")
    return home or (passwd_home(tostring(C.getuid())))
end

function M.discover_user_config_targets(home)
    local targets = json.array()
    for _, relative in ipairs(archive_paths) do
        if fs.lexists(fs.join(home, relative)) then targets[#targets + 1] = relative end
    end
    return targets
end

function M.cultivar_rootstock_seeds(repo, ref, rootstock)
    if not repo or not fs.exists(fs.join(repo, ".git")) then return nil end
    ref, rootstock = ref or "HEAD", rootstock or "arch-systemd"
    assert(not ref:find("%z"), "Invalid Git revision")
    local result = command({ "/usr/bin/git", "-C", repo, "show", "--end-of-options", ref .. ":rootstocks.json" })
    if result.code ~= 0 then return nil end
    local order = {}
    local data = json.decode(result.stdout, { object_order = order })
    local stock = (data.rootstocks or {})[rootstock]
    local groups = stock and stock.core_seeds
    if not groups then return nil end
    local seeds = json.array()
    for _, group in ipairs(order[groups] or {}) do
        for _, seed in ipairs(groups[group]) do seeds[#seeds + 1] = seed end
    end
    return seeds
end

function M.plan(root, options)
    root = assert(fs.realpath(root))
    assert(not (options.baseline and options.snapshot_db), "pass at most one of --baseline or --snapshot-db")
    local installed = M.read_local_pacman_db(fs.join(root, "var/lib/pacman"))
    local requested, source = {}, nil
    for _, package in ipairs(options.keep or {}) do
        package = trim(package)
        if package ~= "" then requested[package] = true end
    end
    local keep = {}
    if options.baseline or options.snapshot_db then
        local path = assert(fs.realpath(options.baseline or options.snapshot_db))
        local packages = options.baseline and preflight.declared_packages(path)
            or sorted_keys(M.read_local_pacman_db(path))
        source = (options.baseline and "baseline:" or "snapshot-db:") .. path
        for _, package in ipairs(packages) do requested[package] = true end
        for package in pairs(requested) do if installed[package] then keep[package] = true end end
    else
        local stock = options.rootstock or "arch-systemd"
        local seeds = M.cultivar_rootstock_seeds(options.cultivar_repo, options.cultivar_ref, stock)
        if seeds then
            source = "rootstocks.json:" .. stock
        else
            seeds = preflight.declared_packages(options.rootstock_file)
            source = "arch-rootstock:" .. options.rootstock_file
        end
        for _, package in ipairs(seeds) do requested[package] = true end
        keep = M.transitive_keep_set(installed, requested)
    end
    if not options.remove_self then
        for _, runtime_pkg in ipairs({ "lua", "luajit" }) do
            if installed[runtime_pkg] then
                for pkg in pairs(M.transitive_keep_set(installed, { [runtime_pkg] = true })) do
                    keep[pkg] = true
                end
            end
        end
    end
    M.check_safety_floor(installed, keep)
    local names, remove = sorted_keys(installed), json.array()
    for _, name in ipairs(names) do if not keep[name] then remove[#remove + 1] = name end end
    local system = transaction.new(root)
    local digest = system:current().current
    local version = digest and (system:manifest(digest).version or "unknown")
    local self_targets = json.array()
    if options.remove_self then
        for _, relative in ipairs({ "usr/bin/tam", "usr/bin/tam-go", "usr/bin/tam-grow", "usr/bin/tam-wipe", "usr/share/doc/tamlinux", "usr/share/tamlinux/lua" }) do
            if fs.lexists(fs.join(root, relative)) then self_targets[#self_targets + 1] = relative end
        end
    end
    local home = options.archive_user_config and M.resolve_user_home(options.user_home)
    return {
        root = root, baseline_source = source, installed_count = #names, keep_count = #names - #remove,
        remove_count = #remove, remove_packages = remove, scion_digest = digest or json.null,
        scion_version = version or json.null, remove_self = options.remove_self or false, self_targets = self_targets,
        archive_user_config = options.archive_user_config or false, archive_home = home or json.null,
        archive_paths = home and M.discover_user_config_targets(home) or json.array(),
        snapshot = root == "/" and not options.no_snapshot,
        graphical_sessions = root == "/" and graphical_sessions() or json.array(),
    }
end

local function describe_sessions(sessions)
    local out = {}
    for _, session in ipairs(sessions) do out[#out + 1] = ("%s (%s)"):format(session.id, session.type) end
    return table.concat(out, ", ")
end

function M.format_plan(plan)
    local lines = {
        "Target root:      " .. plan.root,
        "Baseline source:  " .. plan.baseline_source,
        "Active scion:     " .. (plan.scion_digest ~= json.null
            and ("Tamlinux %s (%s)"):format(plan.scion_version, plan.scion_digest:sub(1, 12)) or "none"),
        "Keep /usr/bin/tam: " .. (plan.remove_self and "no (--self)" or "yes"),
        ("Packages:         %d installed, %d keep, %d remove"):format(
            plan.installed_count, plan.keep_count, plan.remove_count),
    }
    if #plan.remove_packages > 0 then
        lines[#lines + 1] = "Packages to remove:"
        for _, package in ipairs(plan.remove_packages) do lines[#lines + 1] = "  " .. package end
    end
    if plan.archive_user_config then
        local heading = "User config to archive from " .. plan.archive_home .. ":"
        lines[#lines + 1] = heading .. (#plan.archive_paths == 0 and " none found" or "")
        for _, relative in ipairs(plan.archive_paths) do lines[#lines + 1] = "  " .. relative end
    end
    if plan.applied then
        if plan.snapshot_id ~= json.null then lines[#lines + 1] = "Rollback point:   Snapper snapshot #" .. plan.snapshot_id end
        if plan.archive_dir ~= json.null then lines[#lines + 1] = "Archived config:  " .. plan.archive_dir end
        lines[#lines + 1] = "Stump cut complete."
    else
        if #plan.graphical_sessions > 0 then
            lines[#lines + 1] = "Warning: active graphical session detected: " .. describe_sessions(plan.graphical_sessions)
        end
        lines[#lines + 1] = "Dry run only. Re-run with --apply from a text console to execute this stump cut."
    end
    return table.concat(lines, "\n")
end

local function archive_settings(home, paths, uid, gid)
    local stamp = fs.join(home, "tam-old-" .. os.date("%Y%m%d-%H%M%S"))
    local archive, count = stamp, 1
    while fs.lexists(archive) do
        archive = stamp .. "-" .. count
        count = count + 1
    end
    assert(fs.mkdir(archive, tonumber("700", 8)))
    for _, relative in ipairs(paths) do
        local origin, dest = fs.join(home, relative), fs.join(archive, relative)
        if fs.lexists(origin) then
            assert(fs.makedirs(fs.dirname(dest)))
            command({ "/usr/bin/mv", "--", origin, dest }, true)
        end
    end
    if uid and tonumber(C.geteuid()) == 0 then
        command({ "/usr/bin/chown", "-hR", "--", uid .. ":" .. gid, archive }, true)
    end
    return archive
end

local function preserve_bud(system)
    local root = system.root
    local bud_bins = { "tam", "tam-go", "tam-grow", "tam-wipe" }
    local sources = {}
    local has_bin = false
    for _, name in ipairs(bud_bins) do
        local path = fs.join(system.runtime, "bin", name)
        if not fs.is_file(path) then path = fs.join(root, "usr/bin", name) end
        if fs.is_file(path) then
            sources[name] = path
            has_bin = true
        end
    end
    local engine = fs.join(system.runtime, "lib/tamlinux/grow")
    local lua_lib = fs.join(system.runtime, "share/tamlinux/lua")
    if not fs.is_dir(lua_lib) then lua_lib = fs.join(root, "usr/share/tamlinux/lua") end
    local lua_cmods = { "ffi.so", "bit.so" }
    local has_cmod = false
    for _, name in ipairs(lua_cmods) do
        if fs.is_file(fs.join(root, "usr/lib/lua/5.5", name)) then has_cmod = true; break end
    end
    if not has_bin and not fs.is_dir(engine) and not fs.is_dir(lua_lib) and not has_cmod then
        system:locked(function() system:uninstall() end)
        return
    end
    files.tempdir(system.state, ".bud-", function(backup)
        local saved_bins = {}
        local saved_grow = fs.join(backup, "grow")
        local saved_lua = fs.join(backup, "lua")
        local saved_cmod = fs.join(backup, "cmod")
        for _, name in ipairs(bud_bins) do
            if sources[name] then
                local saved = fs.join(backup, name)
                files.copy(assert(fs.realpath(sources[name])), saved, executable)
                saved_bins[name] = saved
            end
        end
        if fs.is_dir(engine) then
            command({ "/usr/bin/cp", "-a", "--", engine, saved_grow }, true)
        end
        if fs.is_dir(lua_lib) then
            command({ "/usr/bin/cp", "-a", "--", lua_lib, saved_lua }, true)
        end
        for _, name in ipairs(lua_cmods) do
            local src = fs.join(root, "usr/lib/lua/5.5", name)
            if fs.is_file(src) then
                assert(fs.makedirs(saved_cmod))
                files.copy(assert(fs.realpath(src)), fs.join(saved_cmod, name), executable)
            end
        end
        system:locked(function() system:uninstall() end)
        for _, name in ipairs(bud_bins) do
            if saved_bins[name] then
                local dest = fs.join(root, "usr/bin", name)
                assert(fs.makedirs(fs.dirname(dest)))
                files.copy(saved_bins[name], dest, executable)
            end
        end
        if fs.is_dir(saved_grow) then
            local dest = fs.join(root, "usr/lib/tamlinux/grow")
            assert(fs.makedirs(dest))
            command({ "/usr/bin/cp", "-a", "--", saved_grow .. "/.", dest }, true)
        end
        if fs.is_dir(saved_lua) then
            local dest = fs.join(root, "usr/lib/tamlinux/grow/lua")
            assert(fs.makedirs(dest))
            command({ "/usr/bin/cp", "-a", "--", saved_lua .. "/.", dest }, true)
        end
        if fs.is_dir(saved_cmod) then
            local dest = fs.join(root, "usr/lib/tamlinux/grow/lua")
            assert(fs.makedirs(dest))
            for _, name in ipairs(lua_cmods) do
                local src = fs.join(saved_cmod, name)
                if fs.is_file(src) then
                    files.copy(src, fs.join(dest, name), executable)
                end
            end
        end
    end)
end

function M.apply(root, options)
    local plan = M.plan(root, options)
    root = plan.root
    local live, snap = root == "/", nil
    if live then
        assert(tonumber(C.geteuid()) == 0, "live `tam chop --apply` must run as root (via sudo or pkexec)")
        assert(#plan.graphical_sessions == 0,
            "exit the graphical desktop first (active session: " .. describe_sessions(plan.graphical_sessions) .. ")")
        transaction.check_console()
        if not options.no_snapshot then
            assert(fs.is_file("/usr/bin/snapper"),
                "snapper is unavailable; pass --no-snapshot only on a non-Snapper rootstock")
            snap = trim(command({ "/usr/bin/snapper", "-c", "root", "create", "-p", "-d", "pre-tam-chop" }, true).stdout)
            files.write("/var/lib/tamlinux-stump-snap", files.data, snap .. "\n")
        end
    end

    if plan.scion_digest ~= json.null then
        local system = transaction.new(root)
        if options.remove_self then system:locked(function() system:uninstall() end)
        else preserve_bud(system) end
        C.rmdir(fs.join(root, "usr/lib/tamlinux"))
        C.rmdir(fs.join(root, "var/lib/tamlinux"))
    end

    if options.remove_self then
        for _, name in ipairs({ "tam", "tam-go", "tam-grow", "tam-wipe" }) do
            local binary = fs.join(root, "usr/bin", name)
            if fs.is_file(binary) or fs.is_link(binary) then assert(fs.unlink(binary)) end
        end
        for _, relative in ipairs({ "usr/lib/tamlinux/grow", "usr/share/doc/tamlinux", "usr/share/tamlinux/lua" }) do
            local directory = fs.join(root, relative)
            if fs.is_dir(directory) then assert(fs.rmtree(directory)) end
        end
    end
    if #plan.remove_packages > 0 then
        if live then
            local argv = { "/usr/bin/pacman", "-R", "--noconfirm", "--" }
            for _, package in ipairs(plan.remove_packages) do argv[#argv + 1] = package end
            proc.run(argv, { check = true, env = environment })
        else
            local installed = M.read_local_pacman_db(fs.join(root, "var/lib/pacman"))
            for _, package in ipairs(plan.remove_packages) do
                if installed[package] then assert(fs.rmtree(installed[package].dir)) end
            end
        end
    end
    local archive
    if plan.archive_user_config and #plan.archive_paths > 0 then
        local home, uid, gid = M.resolve_user_home(options.user_home)
        archive = archive_settings(home, plan.archive_paths, uid, gid)
    end
    plan.applied, plan.snapshot_id, plan.archive_dir = true, snap or json.null, archive or json.null
    return plan
end

return M
