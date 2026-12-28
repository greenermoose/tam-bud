-- The Grow command and its internal source transaction entry point.
local ffi = require("ffi")
local cli = require("tam.cli")
local bit = require("bit")
local fs = require("tam.posix")
local json = require("tam.json")
local build = require("tam_grow.build")
local chop = require("tam_grow.chop")
local elevate = require("tam_grow.elevate")
local files = require("tam_grow.files")
local guide = require("tam_grow.guide")
local install_help = require("tam_grow.help")
local manifest = require("tam_grow.manifest")
local preflight = require("tam_grow.preflight")
local serve = require("tam_grow.serve")
local session = require("tam_grow.session")
local sources = require("tam_grow.sources")
local transaction = require("tam_grow.transaction")
local verify = require("tam_grow.verify")

local M = {}
local C = ffi.C

local options = {
    flags = { apply = true, self = true, ["archive-user-config"] = true, ["no-snapshot"] = true, json = true,
        ["live-recovery"] = true, help = true, ["allow-missing-pkgs"] = true, ["skip-sigs"] = true,
        yes = true, ["dry-run"] = true, ["essential-only"] = true, ["skip-fetch"] = true },
    options = { work = true, repos = true, ["cultivar-repo"] = true, ["cultivar-ref"] = true, cultivar = true,
        root = true, stage = true, digest = true, baseline = true, ["snapshot-db"] = true, ["user-home"] = true,
        plan = true, session = true, source = true, media = true, ["base-url"] = true, ["git-url"] = true,
        ["pkg-url"] = true, ["pkg-cache"] = true, ["sync-db"] = true, ["http-port"] = true, ["git-port"] = true,
        ["install-help"] = true, ["build-user"] = true, jobs = true },
    multi = { keep = true, ["extra-pkg"] = true },
    shorts = { h = "help" },
}

local function report(problems, heading)
    assert(#problems == 0, heading .. ":\n  " .. table.concat(problems, "\n  "))
end

local function selected_stage(settings)
    local work = assert(fs.realpath(settings.work))
    local stage = assert(fs.realpath(fs.join(work, "build")))
    assert(fs.dirname(stage) == fs.join(work, "stages"), "selected stage is outside the build directory")
    local digest = fs.basename(stage)
    local receipt = manifest.verified_stage(stage, digest)
    local expected = build.revisions(settings.repos, settings.cultivar_repo, settings.cultivar_ref, settings.cultivar)
    preflight.require_rootstock(settings.root, receipt)
    assert(manifest.encode(receipt.components) == manifest.encode(expected),
        "run build before installing the selected revisions")
    return stage, digest, receipt
end

local function package_requirements(settings)
    local stock = preflight.detect_rootstock(settings.root)
    local alpine = stock == "alpine-openrc"
    local void = stock == "void-runit"
    local gentoo = stock == "gentoo-openrc"
    local checkout = build.cultivar_repo_path(settings.repos, settings.cultivar_repo)
    if not fs.exists(fs.join(checkout, ".git")) then
        assert(not alpine, "Alpine requires a cultivar checkout with apk dependencies")
        assert(not void, "Void requires a cultivar checkout with xbps dependencies")
        assert(not gentoo, "Gentoo requires a cultivar checkout with Portage dependencies")
        return {}, nil
    end
    local product = build.resolve_cultivar_ref(checkout, settings.cultivar, settings.cultivar_ref)
    if alpine or void or gentoo then
        local packages = preflight.cultivar_dependencies(checkout, product, stock)
        local label = alpine and "Alpine" or (void and "Void" or "Gentoo")
        assert(packages and #packages > 0, ("no %s packages for the selected cultivar"):format(label))
        return {}, packages
    end
    local packages = preflight.cultivar_dependencies(checkout, product)
        or preflight.declared_packages(settings.arch_packages)
    return preflight.cultivar_rootstock_problems(checkout, product),
        preflight.pane_packages(packages)
end

local function stage_ownership(settings, problems)
    if not fs.lexists(fs.join(settings.work, "build")) then return false end
    local _, _, receipt = selected_stage(settings)
    local system = transaction.new(settings.root)
    local ok, reason = pcall(system.check_ownership, system, receipt.files)
    if not ok then problems[#problems + 1] = tostring(reason) end
    return true
end

local function report_passed(settings, built, message)
    print(message)
    if built then print("Destination ownership checks passed for the selected stage.")
    else print("Run tam grow build to stage the files, then repeat preflight to check destination ownership.") end
    local ok_hw, diag = pcall(preflight.hardware_diagnostics, {
        root = settings.root,
        sysfs_root = os.getenv("TAM_HARDWARE_SYSFS_ROOT") or "",
    })
    if ok_hw and diag then
        local formatted = preflight.format_hardware_diagnostics(diag)
        if formatted then print(formatted) end
    end
end

local function do_preflight(settings)
    local stock = preflight.detect_rootstock(settings.root)
    local problems = preflight.build_problems(build.environment, stock)
    if stock == "alpine-openrc" then
        for _, message in ipairs(preflight.openrc_problems(settings.root)) do
            problems[#problems + 1] = message
        end
        local ok, missing = pcall(function()
            local _, packages = package_requirements(settings)
            return preflight.missing_apk_packages(settings.root, packages)
        end)
        if not ok then
            problems[#problems + 1] = tostring(missing)
        elseif #missing > 0 then
            problems[#problems + 1] = "Missing apk packages: " .. table.concat(missing, " ")
            problems[#problems + 1] = "Check matching main and community repositories in /etc/apk/repositories."
        end
        local built = stage_ownership(settings, problems)
        report(problems, "Alpine preflight found problems")
        report_passed(settings, built, "Alpine build and OpenRC prerequisites passed.")
        return
    elseif stock == "void-runit" then
        for _, message in ipairs(preflight.runit_problems(settings.root)) do
            problems[#problems + 1] = message
        end
        local ok, missing = pcall(function()
            local _, packages = package_requirements(settings)
            return preflight.missing_xbps_packages(settings.root, packages)
        end)
        if not ok then
            problems[#problems + 1] = tostring(missing)
        elseif #missing > 0 then
            problems[#problems + 1] = "Missing xbps packages: " .. table.concat(missing, " ")
            problems[#problems + 1] = "Install missing Void packages as root with:\n  xbps-install -Sy " .. table.concat(missing, " ")
        end
        local built = stage_ownership(settings, problems)
        report(problems, "Void preflight found problems")
        report_passed(settings, built, "Void build and runit prerequisites passed.")
        return
    elseif stock == "gentoo-openrc" then
        for _, message in ipairs(preflight.gentoo_openrc_problems(settings.root)) do
            problems[#problems + 1] = message
        end
        local ok, missing = pcall(function()
            local _, packages = package_requirements(settings)
            return preflight.missing_portage_packages(settings.root, packages)
        end)
        if not ok then
            problems[#problems + 1] = tostring(missing)
        elseif #missing > 0 then
            problems[#problems + 1] = "Missing Portage packages: " .. table.concat(missing, " ")
            problems[#problems + 1] = "Install missing Gentoo packages as root with:\n  emerge --ask --noreplace --getbinpkg " .. table.concat(missing, " ")
        end
        local built = stage_ownership(settings, problems)
        report(problems, "Gentoo preflight found problems")
        report_passed(settings, built, "Gentoo build and OpenRC prerequisites passed.")
        return
    end
    local required, packages = package_requirements(settings)
    for _, reason in ipairs(required) do problems[#problems + 1] = reason end
    local built = stage_ownership(settings, problems)
    for _, reason in ipairs(preflight.runtime_problems(settings.root, packages)) do problems[#problems + 1] = reason end
    if #problems ~= 0 then
        local ok, missing = pcall(preflight.missing_pacman_packages, settings.root, settings.arch_packages, packages)
        local message = "preflight found problems:\n  " .. table.concat(problems, "\n  ")
        if ok and #missing > 0 then
            message = message .. "\nInstall missing Arch packages with:\n  pacman -S --needed " .. table.concat(missing, " ")
        end
        error(message, 0)
    end
    report_passed(settings, built, "Native build and runtime prerequisites passed.")
end

local function run(argv)
    local result = elevate.run(argv)
    assert(result.code == 0, ("command failed (exit %d): %s"):format(result.code, table.concat(argv, " ")))
end

local function do_deps(settings)
    local required, packages = package_requirements(settings)
    assert(#required == 0, table.concat(required, "; "))
    local stock = preflight.detect_rootstock(settings.root)
    local alpine = stock == "alpine-openrc"
    local void = stock == "void-runit"
    local gentoo = stock == "gentoo-openrc"
    local missing = alpine and preflight.missing_apk_packages(settings.root, packages)
        or (void and preflight.missing_xbps_packages(settings.root, packages)
        or (gentoo and preflight.missing_portage_packages(settings.root, packages)
        or preflight.missing_pacman_packages(settings.root, settings.arch_packages, packages)))
    local argv
    if alpine then
        argv = { "/sbin/apk", "add", "--" }
    elseif void then
        argv = { "/usr/bin/xbps-install", "-Sy", "--" }
    elseif gentoo then
        if settings.pkg_url then
            local mirror = sources.validate_gentoo_mirror_url(settings.pkg_url)
            argv = sources.gentoo_emerge(mirror)
            for _, word in ipairs({ "--noreplace", "--getbinpkg", "--binpkg-respect-use=y", "--autounmask=n", "--" }) do
                argv[#argv + 1] = word
            end
        else
            argv = { "/usr/bin/emerge", "--noreplace", "--getbinpkg", "--binpkg-respect-use=y", "--autounmask=n", "--" }
        end
    else
        argv = { "/usr/bin/pacman", "-S", "--needed", "--" }
    end
    if settings.json_output then
        assert(not settings.apply, "--json only lists packages; omit --apply")
        io.write(manifest.encode({ missing = json.array(missing) }))
    elseif #missing == 0 then
        print("All declared rootstock ecosystem packages are installed.")
    elseif settings.apply then
        assert(settings.root == "/", "--apply only installs packages on the live root /")
        for _, option in ipairs(missing) do argv[#argv + 1] = option end
        if not gentoo then
            local words = sources.site_words(stock, settings.pkg_url)
            argv = table.move(argv, 1, #argv, #words + 1, words)
        end
        if C.geteuid() ~= 0 then table.insert(argv, 1, "/usr/bin/pkexec") end
        run(argv)
    else
        print("Missing rootstock ecosystem packages:\n  " .. table.concat(missing, " "))
        if alpine then
            print("Check Alpine main and community repositories. Install as root with:\n  apk add " .. table.concat(missing, " "))
        elseif void then
            print("Install as root with:\n  xbps-install -Sy " .. table.concat(missing, " "))
        elseif gentoo then
            print("Install as root with:\n  emerge --ask --noreplace --getbinpkg " .. table.concat(missing, " "))
        else
            print("Run this again with --apply, or install as root with:\n  pacman -S --needed " .. table.concat(missing, " "))
        end
    end
end

local function do_status(root)
    local system = transaction.new(root)
    local active = system:current()
    if not active.current then
        print("No active Tamlinux scion installed.")
        return
    end
    print("Active scion:   Tamlinux " .. (system:manifest(active.current).version or "unknown"))
    print("Active digest:  " .. active.current)
    print("Rollback to:    " .. (active.previous or "none"))
    print("Anchor " .. manifest.floor .. ": " .. (system:anchor(active) or "not retained"))
    if fs.is_dir(system.versions) then
        local retained = {}
        for _, name in ipairs(assert(fs.listdir(system.versions))) do
            if fs.is_dir(fs.join(system.versions, name)) then retained[#retained + 1] = name:sub(1, 12) end
        end
        print("Retained trees: " .. (#retained > 0 and table.concat(retained, ", ") or "none"))
    end
end

function M.privileged_command(script, args, root)
    local argv = { "/usr/bin/pkexec", preflight.lua_command(root or "/"), "-E", script }
    for _, item in ipairs(args) do argv[#argv + 1] = item end
    return argv
end

function M.parse_verbosity(argv)
    local level = 1
    local filtered = {}
    local i, n, end_opts = 1, #argv, false
    local function parse_level(val)
        local num = tonumber(val)
        if not num or math.floor(num) ~= num or num < 0 or num > 3 then
            error("invalid --verbosity level (expected 0, 1, 2, or 3): " .. tostring(val), 0)
        end
        return num
    end
    while i <= n do
        local a = argv[i]
        if end_opts then
            filtered[#filtered + 1] = a
            i = i + 1
        elseif a == "--" then
            end_opts = true
            filtered[#filtered + 1] = a
            i = i + 1
        elseif a == "-q" or a == "--quiet" then
            level = 0
            i = i + 1
        elseif a == "--verbose" then
            level = math.min(3, (level == 0 and 1 or level) + 1)
            i = i + 1
        elseif a:match("^%-v+$") then
            local count = #a - 1
            level = math.min(3, (level == 0 and 1 or level) + count)
            i = i + 1
        elseif a == "--verbosity" then
            i = i + 1
            if i > n then error("option --verbosity requires a value (0, 1, 2, or 3)", 0) end
            level = parse_level(argv[i])
            i = i + 1
        elseif a:sub(1, 12) == "--verbosity=" then
            level = parse_level(a:sub(13))
            i = i + 1
        else
            filtered[#filtered + 1] = a
            i = i + 1
        end
    end
    return level, filtered
end

local function log_line(verbosity, min_level, msg)
    if verbosity >= min_level then
        io.write(msg .. "\n")
        io.flush()
    end
end

-- A killed installation leaves its private copy behind. Each running one
-- holds a lock on its directory, so an unlocked directory is abandoned.
local function claim_operation(parent, operation)
    local held, claimed = {}, {}
    local function lock(path, flags)
        local fd = C.open(path, bit.bor(fs.O_RDONLY, fs.O_DIRECTORY, fs.O_NOFOLLOW))
        if fd < 0 then return end
        if C.flock(fd, flags) == 0 then return fd end
        C.close(fd)
    end
    local guard = assert(lock(parent, fs.LOCK_EX), "cannot lock " .. parent)
    local ok, reason = pcall(function()
        held.fd = assert(lock(operation, bit.bor(fs.LOCK_EX, fs.LOCK_NB)), "cannot lock " .. operation)
        for _, name in ipairs(assert(fs.listdir(parent))) do
            local path = fs.join(parent, name)
            local info = name:match("^tam%-grow%-%w+$") and path ~= operation and fs.lstat(path)
            if info and info.is_dir and info.uid == tonumber(C.geteuid()) then
                local fd = lock(path, bit.bor(fs.LOCK_EX, fs.LOCK_NB))
                if fd then
                    claimed[#claimed + 1] = name
                    local removed, detail = fs.rmtree(path)
                    C.close(fd)
                    assert(removed, detail)
                end
            end
        end
    end)
    C.close(guard)
    if not ok then
        if held.fd then C.close(held.fd) end
        error(reason, 0)
    end
    return held.fd, #claimed
end

function M.install_live_stage(stage, digest, parent, verbosity)
    verbosity = verbosity == nil and 1 or verbosity
    local t0 = fs.monotonic()
    log_line(verbosity, 1, ("Previewing stage %s..."):format(digest:sub(1, 12)))
    local preview = transaction.run("preview", { root = "/", stage = stage, digest = digest })
    log_line(verbosity, 2, ("Preview complete (%.2fs)."):format(fs.monotonic() - t0))
    parent = parent or "/root"
    local held
    local ok, reason = pcall(files.tempdir, parent, "tam-grow-", function(operation)
        local abandoned
        held, abandoned = claim_operation(parent, operation)
        if abandoned > 0 then
            log_line(verbosity, 1, ("Removed %d copies left by interrupted installations."):format(abandoned))
        end
        local t_clone = fs.monotonic()
        log_line(verbosity, 1, "Cloning stage to temporary directory...")
        local copy = fs.join(operation, digest)
        build.clone_tree(stage, copy)
        log_line(verbosity, 2, ("Stage cloned (%.2fs)."):format(fs.monotonic() - t_clone))
        local plan = fs.join(operation, "plan.json")
        files.write(plan, files.private, manifest.encode({ host = transaction.host(), target = preview }))
        transaction.install_plan(plan, { verbosity = verbosity })
    end)
    if held then C.close(held) end
    if not ok then error(reason, 0) end
end

local function apply_stage(settings, stage, digest)
    local verbosity = settings.verbosity == nil and 1 or settings.verbosity
    if settings.root ~= "/" then
        transaction.run("install", { root = settings.root, stage = stage, digest = digest, verbosity = verbosity })
    elseif C.geteuid() ~= 0 then
        local args = { "install", "--stage", stage, "--digest", digest, "--root", "/" }
        if verbosity ~= 1 then
            args[#args + 1] = "--verbosity"
            args[#args + 1] = tostring(verbosity)
        end
        run(M.privileged_command(settings.script, args))
    else
        M.install_live_stage(stage, digest, nil, verbosity)
    end
end

-- What a live recovery would do, for a caller who has not passed --apply.
function M.live_recovery_notice(action, target)
    local what = {
        rollback = "switch this computer to installation " .. (target and target:sub(1, 12) or "recorded as previous"),
        resume = "finish the interrupted change on this computer",
        uninstall = "remove Tamlinux from this computer",
    }
    return ("Nothing was changed. This would %s. To do it, run: tam grow %s --apply"):format(what[action],
        action .. (action == "rollback" and target and " --digest " .. target or ""))
end

local function do_recovery(settings, action)
    local target = settings.digest
    local system = transaction.new(settings.root)
    -- An interrupted installation records its own rollback target.
    if action == "rollback" and not fs.lexists(system.pending) then
        local active = system:current()
        assert(active.current, "no active Tamlinux scion to roll back")
        target = assert(target or active.previous, "no previous cultivar digest recorded for rollback")
        if target == active.current then
            print("Already at digest " .. target .. ".")
            return
        end
    end
    local live = settings.root == "/"
    -- On 2026-12-25 a test script removed the running installation this way.
    assert(not live or settings.apply, M.live_recovery_notice(action, target))
    if live and C.geteuid() ~= 0 then
        local args = { "transaction", action, "--root", "/", "--live-recovery" }
        if target then
            args[#args + 1] = "--digest"
            args[#args + 1] = target
        end
        run(M.privileged_command(settings.script, args))
    else
        transaction.run(action, { root = settings.root, digest = target, live_recovery = live })
    end
end

local function do_chop(settings)
    if settings.apply and settings.root == "/" and C.geteuid() ~= 0 then
        local args = { "chop", "--apply", "--root", "/", "--repos", settings.repos,
            "--cultivar-ref", settings.cultivar_ref }
        for _, option in ipairs({
            { "--baseline", settings.baseline }, { "--snapshot-db", settings.snapshot_db },
            { "--cultivar-repo", settings.cultivar_repo }, { "--user-home", settings.user_home },
        }) do
            if option[2] then
                args[#args + 1] = option[1]
                args[#args + 1] = fs.abspath(option[2])
            end
        end
        for _, package in ipairs(settings.keep) do
            args[#args + 1] = "--keep"
            args[#args + 1] = package
        end
        for _, flag in ipairs({
            { "--self", settings.remove_self }, { "--archive-user-config", settings.archive_user_config },
            { "--no-snapshot", settings.no_snapshot }, { "--json", settings.json_output },
        }) do
            if flag[2] then args[#args + 1] = flag[1] end
        end
        run(M.privileged_command(settings.script, args))
        return
    end
    local checkout = build.cultivar_repo_path(settings.repos, settings.cultivar_repo)
    if fs.exists(fs.join(checkout, ".git")) then settings.cultivar_repo = checkout end
    local plan = (settings.apply and chop.apply or chop.plan)(settings.root, settings)
    io.write(settings.json_output and manifest.encode(plan) or chop.format_plan(plan) .. "\n")
end

local function help(transaction_mode)
    if transaction_mode then
        print("usage: transaction {install,preview,status,resume,rollback,uninstall} --root DIR [--stage DIR --digest HASH]")
        print("       transaction install --plan FILE [--quiet | --verbose | -vv | --verbosity 0..3]")
    else
        print("usage: tam grow [grow|guide|check|deps|build|size|delivery|apply|resume|rollback|uninstall|verify|status|fetch|check-sources|pack-media|serve|help] [OPTIONS]")
        print("  --cultivar NAME|VERSION   --repos DIR   --work DIR   --root DIR")
        print("  --source internet|local|media   --media DIR   --git-url URL   --pkg-url URL")
        print("  --yes   --dry-run   --essential-only   --skip-fetch   --build-user NAME   --jobs N")
        print("  -q, --quiet   -v, --verbose   -vv   --verbosity 0..3")
    end
end

function M.run(argv, grow_dir, script)
    C.umask(tonumber("022", 8))
    local verbosity, filtered_argv = M.parse_verbosity(argv)
    local parsed = cli.parse(filtered_argv, options)
    local position = parsed.positional
    local transaction_mode = position[1] == "transaction"
    if parsed.help then help(transaction_mode); return end
    if transaction_mode then
        assert(#position == 2, "expected a source transaction action")
        local result = transaction.run(position[2], {
            plan = parsed.plan, root = parsed.root, stage = parsed.stage,
            digest = parsed.digest, live_recovery = parsed["live-recovery"],
            verbosity = verbosity,
        })
        if result then io.write(manifest.encode(result)) end
        return
    end
    if position[1] == "help" then
        install_help.show(grow_dir, table.concat(position, " ", 2))
        return
    end
    if position[1] == "serve-http" then
        serve.serve_http(assert(parsed.root, "--root DIR is required for serve-http"), parsed["http-port"])
        return
    end
    if position[1] == "serve" then
        local serve_root = assert(fs.realpath(parsed.root or "/"))
        local serve_stock = preflight.detect_rootstock(serve_root)
        assert(serve_stock ~= "void-runit", preflight.void_pending)
        assert(serve_stock ~= "gentoo-openrc", preflight.gentoo_pending)
        local sub = position[2] or "status"
        if sub == "start" then
            local info = serve.start({
                repos = parsed.repos or "..",
                pkg_cache = parsed["pkg-cache"],
                sync_db = parsed["sync-db"],
                http_port = parsed["http-port"],
                git_port = parsed["git-port"],
                script = script,
            })
            if parsed.json then
                io.write(manifest.encode(info))
            else
                print("Started transient idol units: " .. info.http_unit .. ", " .. info.git_unit)
                print("HTTP mirror: 127.0.0.1:" .. info.http_port .. " (/pkg/)")
                print("Git daemon:  127.0.0.1:" .. info.git_port .. " (forward to target 127.0.0.1:" .. info.target_git_port .. ")")
                print("Connect with:\n  " .. info.ssh_command)
            end
        elseif sub == "stop" then
            local info = serve.stop()
            if parsed.json then
                io.write(manifest.encode(info))
            else
                print(("Stopped idol units (%s=%s, %s=%s).")
                    :format(serve.http_unit, info.http_state, serve.git_unit, info.git_state))
            end
        elseif sub == "status" then
            local info = serve.status()
            if parsed.json then
                io.write(manifest.encode(info))
            else
                print(("%s: %s\n%s: %s"):format(info.http_unit, info.http_state, info.git_unit, info.git_state))
            end
        else
            error("unknown serve action: " .. sub .. " (expected start, stop, or status)", 0)
        end
        return
    end
    assert(#position <= 1, "expected one Grow action")
    local action = position[1] or "grow"
    if action == "session-ready" then
        assert(C.geteuid() ~= 0, "Tamlinux session settings must run as your regular user")
        assert(not parsed.session or parsed.session == "pane", "unknown session: " .. (parsed.session or ""))
        local runtime = fs.dirname(fs.dirname(fs.dirname(grow_dir)))
        session.ready(session.new(fs.environ()), fs.join(runtime, "defaults/home"),
            "/var/lib/tamlinux/active.json", "/var/lib/tamlinux/pending.json")
        return
    end
    if action == "check" then action = "preflight" elseif action == "apply" then action = "install" end
    -- Only the guide can rehearse. Every other action would do its work.
    assert(not parsed["dry-run"] or action == "guide",
        "--dry-run works only with guide; " .. action .. " did nothing")
    local settings = {
        root = assert(fs.realpath(parsed.root or "/")),
        repos = fs.abspath(parsed.repos or ".."), work = fs.abspath(parsed.work or "/tmp/tam-bud-grow"),
        cultivar_repo = parsed["cultivar-repo"] and fs.abspath(parsed["cultivar-repo"]),
        cultivar_ref = parsed["cultivar-ref"] or "HEAD", cultivar = parsed.cultivar,
        script = script, digest = parsed.digest, apply = parsed.apply, json_output = parsed.json,
        baseline = parsed.baseline, snapshot_db = parsed["snapshot-db"], keep = parsed.keep,
        remove_self = parsed.self, archive_user_config = parsed["archive-user-config"],
        user_home = parsed["user-home"], no_snapshot = parsed["no-snapshot"],
        pkg_url = parsed["pkg-url"], jobs = parsed.jobs,
        verbosity = verbosity,
        arch_packages = fs.join(grow_dir, "arch-packages"), rootstock_file = fs.join(grow_dir, "arch-rootstock"),
    }
    local stock = preflight.detect_rootstock(settings.root)
    if stock == "alpine-openrc" then
        local unsupported = { chop = true, ["pack-media"] = true }
        assert(not unsupported[action], preflight.alpine_pending)
    elseif stock == "void-runit" then
        local unsupported = { chop = true, ["pack-media"] = true }
        assert(not unsupported[action], preflight.void_pending)
    elseif stock == "gentoo-openrc" then
        local unsupported = { chop = true, ["pack-media"] = true }
        assert(not unsupported[action], preflight.gentoo_pending)
    end
    if action == "size" then
        local size = require("tam_grow.footprint")
        local current = size.stage(parsed.stage or fs.join(settings.work, "build"))
        local before = parsed.baseline and size.stage(parsed.baseline) or size.baseline
        size.compare(current, before)
        if parsed.json then io.write(manifest.encode(current)) else size.print(current) end
    elseif action == "grow" or action == "build" then
        if action == "grow" then do_preflight(settings) end
        build.build(settings.repos, settings.work, grow_dir, settings.cultivar_repo, settings.cultivar_ref, settings.cultivar,
            { essential_only = parsed["essential-only"] == true, jobs = parsed.jobs })
        if action == "grow" then
            do_preflight(settings)
            local stage, digest = selected_stage(settings)
            apply_stage(settings, stage, digest)
            if settings.root ~= "/" or C.geteuid() ~= 0 then
                report(verify.verify_root(settings.root), "post-install verification failed")
                print("Tamlinux scion verification passed.")
            end
        end
    elseif action == "guide" then
        guide.run({
            root = settings.root,
            repos = settings.repos,
            work = settings.work,
            cultivar = settings.cultivar,
            cultivar_repo = settings.cultivar_repo,
            cultivar_ref = settings.cultivar_ref,
            source = parsed.source,
            media = parsed.media and fs.abspath(parsed.media),
            base_url = parsed["base-url"],
            git_url = parsed["git-url"],
            pkg_url = parsed["pkg-url"],
            arch_packages = settings.arch_packages,
            grow_dir = grow_dir,
            script = script,
            yes = parsed.yes,
            dry_run = parsed["dry-run"],
            essential_only = parsed["essential-only"],
            skip_fetch = parsed["skip-fetch"],
            build_user = parsed["build-user"],
            jobs = parsed.jobs,
        })
    elseif action == "preflight" then do_preflight(settings)
    elseif action == "deps" then do_deps(settings)
    elseif action == "status" then do_status(settings.root)
    elseif action == "rollback" or action == "resume" or action == "uninstall" then do_recovery(settings, action)
    elseif action == "verify" then
        assert(settings.root ~= "/" or C.geteuid() ~= 0, "run verify as your regular user, not root")
        report(verify.verify_root(settings.root), "post-install verification failed")
        local label = (stock == "alpine-openrc" or stock == "gentoo-openrc") and "OpenRC session"
            or (stock == "void-runit" and "runit session" or "user units")
        print(("Tamlinux scion verification passed (permissions, cursor, version notes, terminal, browser, %s, prerequisites).")
            :format(label))
    elseif action == "delivery" then
        local _, _, receipt = selected_stage(settings)
        io.write(manifest.encode({
            format = 1, backend = "source-install", rootstock = receipt.rootstock or "arch-systemd",
            version = receipt.version, components = receipt.components,
        }))
    elseif action == "fetch" then
        local result = sources.fetch({
            source = parsed.source or "internet",
            repos = settings.repos,
            media = parsed.media and fs.abspath(parsed.media),
            base_url = parsed["base-url"],
            git_url = parsed["git-url"],
            cultivar = settings.cultivar,
            cultivar_ref = settings.cultivar_ref,
        })
        if settings.json_output then
            io.write(manifest.encode(result))
        else
            print(("Fetched %d pinned repositories for %s (%s) from %s into %s.")
                :format(result.repos_fetched, result.version, result.product:sub(1, 7), result.source, result.repos))
        end
    elseif action == "check-sources" then
        local result = sources.check_sources({
            source = parsed.source or "internet",
            repos = settings.repos,
            cultivar_repo = settings.cultivar_repo,
            cultivar = settings.cultivar,
            cultivar_ref = settings.cultivar_ref,
            media = parsed.media and fs.abspath(parsed.media),
            base_url = parsed["base-url"],
            git_url = parsed["git-url"],
            pkg_url = parsed["pkg-url"],
            verify_sigs = not parsed["skip-sigs"],
        })
        if settings.json_output then
            io.write(manifest.encode(result))
        else
            print(("Source verification passed (%s): %s (%s), %d repos, %d packages checked.")
                :format(result.source, result.version, result.product:sub(1, 7),
                    result.repos_verified, result.packages_verified))
        end
    elseif action == "pack-media" then
        local result = sources.pack_media({
            media = assert(parsed.media, "--media DIR is required") and fs.abspath(parsed.media),
            repos = settings.repos,
            cultivar_repo = settings.cultivar_repo,
            cultivar = settings.cultivar,
            cultivar_ref = settings.cultivar_ref,
            pkg_cache = parsed["pkg-cache"],
            sync_db = parsed["sync-db"],
            extra_pkg = parsed["extra-pkg"],
            install_help = parsed["install-help"],
            allow_missing_pkgs = parsed["allow-missing-pkgs"],
        })
        if settings.json_output then
            io.write(manifest.encode(result))
        else
            print(("Packed offline media for %s (%s) into %s (%d repos, %d packages, %d files).")
                :format(result.version, result.product:sub(1, 7), result.media,
                    result.repos_packed, result.packages_packed, result.files_recorded))
        end
    elseif action == "chop" then do_chop(settings)
    elseif action == "install" then
        assert(parsed.root,
            "pass --root <dir> for an isolated rehearsal, or use an approved SOURCE_PLAN for live installs")
        local stage, digest
        if parsed.stage or parsed.digest then
            assert(parsed.stage and parsed.digest, "pass both --stage and --digest together")
            stage, digest = assert(fs.realpath(parsed.stage)), parsed.digest
        else
            stage, digest = selected_stage(settings)
        end
        apply_stage(settings, stage, digest)
    else
        error("unknown Grow action: " .. action, 0)
    end
end

return M
