-- Unit and fixture tests for bin/tam-upgrade.lua.
local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/../tools/lib/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local ffi = require("ffi")
local bit = require("bit")
local posix = require("tam.posix")
local proc = require("tam.proc")
local json = require("tam.json")
local T = require("test")

local C = posix.C
local REPO = assert(posix.realpath(script_dir .. "/.."))
local UPGRADE_PATH = posix.exists(REPO .. "/bin/tam-upgrade.lua")
    and (REPO .. "/bin/tam-upgrade.lua")
    or (REPO .. "/bin/tam-upgrade")

local function load_upgrade_module()
    local prev = os.getenv("TAM_UPGRADE_LIB")
    C.setenv("TAM_UPGRADE_LIB", "1", 1)
    local ok, mod = pcall(dofile, UPGRADE_PATH)
    if prev ~= nil then
        C.setenv("TAM_UPGRADE_LIB", prev, 1)
    else
        C.unsetenv("TAM_UPGRADE_LIB")
    end
    if not ok then error(mod, 0) end
    return mod
end

local module = load_upgrade_module()

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function b64encode(data)
    local out = {}
    local n = #data
    local i = 1
    while i <= n do
        local a = data:byte(i)
        local b = (i + 1 <= n) and data:byte(i + 1) or 0
        local c = (i + 2 <= n) and data:byte(i + 2) or 0
        local v = bit.bor(bit.lshift(a, 16), bit.lshift(b, 8), c)
        local c1 = bit.band(bit.rshift(v, 18), 63) + 1
        local c2 = bit.band(bit.rshift(v, 12), 63) + 1
        local c3 = bit.band(bit.rshift(v, 6), 63) + 1
        local c4 = bit.band(v, 63) + 1
        out[#out + 1] = B64:sub(c1, c1)
        out[#out + 1] = B64:sub(c2, c2)
        out[#out + 1] = (i + 1 <= n) and B64:sub(c3, c3) or "="
        out[#out + 1] = (i + 2 <= n) and B64:sub(c4, c4) or "="
        i = i + 3
    end
    return table.concat(out)
end

local function with_env(overrides, fn)
    local saved = {}
    for k, v in pairs(overrides) do
        saved[k] = os.getenv(k)
        if v == nil then
            C.unsetenv(k)
        else
            C.setenv(k, tostring(v), 1)
        end
    end
    local ok, res = pcall(fn)
    for k in pairs(overrides) do
        local old = saved[k]
        if old == nil then
            C.unsetenv(k)
        else
            C.setenv(k, old, 1)
        end
    end
    if not ok then error(res, 0) end
    return res
end

local function capture_print(fn)
    local buf = {}
    local old_print = _G.print
    _G.print = function(...)
        local parts = {}
        local n = select("#", ...)
        for i = 1, n do parts[i] = tostring(select(i, ...)) end
        buf[#buf + 1] = table.concat(parts, "\t") .. "\n"
    end
    local ok, res = pcall(fn)
    _G.print = old_print
    if not ok then error(res, 0) end
    return res, table.concat(buf)
end

local function cleanup_ph(ph)
    if not ph.reaped then
        C.kill(ph.pid, posix.SIGKILL)
        local st = ffi.new("int[1]")
        while C.waitpid(ph.pid, st, 0) < 0 and ffi.errno() == posix.EINTR do end
        ph.reaped = true
    end
    if not ph.closed then
        ph.closed = true
        if ph.fd and ph.fd >= 0 then C.close(ph.fd) end
    end
end

local function activate_fixture(home, sha, opts)
    opts = opts or {}
    local fail_tam_test = opts.fail_tam_test == true
    local preexisting = opts.preexisting == true
    local prompts = opts.prompts

    local item = {
        stage = "development",
        command = "0.31.0",
        corpus = "0.32.0",
        revision = sha,
        build = {
            libtam_revision = "c081708b5ed2c8ade4ecdf171cebc110c2cb316f",
            libtam_version = "0.2.0",
            tam_alot_revision = string.rep("a", 40),
        },
    }

    local function fake_run(argv, _env, _timeout, _output_limit, _log_path, cwd)
        if argv[1] == "git" then
            local has_init = false
            for i = 1, #argv do
                if argv[i] == "init" then has_init = true; break end
            end
            if has_init then
                local clone = argv[#argv]
                assert(posix.mkdir(clone))
                if posix.basename(clone) == "libtam" then
                    assert(posix.mkdir(clone .. "/include"))
                    assert(posix.write_file(clone .. "/include/tam.h", '#define TAM_VERSION_STRING "0.2.0"\n'))
                end
            end
        end
        if argv[1] == "make" and argv[2] == "test-command" and cwd and posix.basename(cwd) == "tam" and fail_tam_test then
            module.check_error("build_failed", "injected test failure")
        end
        if argv[1] == "make" and argv[2] == "install-full" and cwd and posix.basename(cwd) == "tam" then
            local prefix_val = nil
            for i = 1, #argv do
                if argv[i]:sub(1, 7) == "PREFIX=" then
                    prefix_val = argv[i]:sub(8)
                    break
                end
            end
            assert(prefix_val)
            assert(posix.makedirs(prefix_val .. "/bin"))
            for _, name in ipairs({ "tam", "tam-man", "tam-info", "tam-upgrade" }) do
                assert(posix.write_file(prefix_val .. "/bin/" .. name, "#!/bin/sh\nexit 0\n"))
            end
        end
        return nil
    end

    local package_bin = home .. "/packaged/bin"
    assert(posix.makedirs(package_bin))
    assert(posix.write_file(package_bin .. "/tam", "#!/bin/sh\nexit 0\n"))
    assert(posix.chmod(package_bin .. "/tam", tonumber("755", 8)))
    if preexisting then
        local old = home .. "/.local/bin/tam"
        assert(posix.makedirs(posix.dirname(old)))
        assert(posix.write_file(old, "unowned endpoint\n"))
    end

    local function fake_run_cmd(argv, _opts)
        if argv[1] == "git" and argv[#argv - 1] == "rev-parse" and argv[#argv] == "HEAD" then
            local map = {
                tam = sha,
                ["tam-alot"] = string.rep("a", 40),
                libtam = "c081708b5ed2c8ade4ecdf171cebc110c2cb316f",
            }
            local output = map[posix.basename(argv[3])]
            return { returncode = 0, stdout = output .. "\n" }
        end
        if argv[#argv] == "--version" then
            if argv[1] == (package_bin .. "/tam") then
                return { returncode = 0, stdout = "tam command 0.30.0\n" }
            end
            return { returncode = 0, stdout = "tam command 0.31.0\nknowledge corpus 0.32.0\nlibtam 0.2.0\n" }
        end
        return { returncode = 0, stdout = "" }
    end

    local function accept_preview(prompt)
        if prompts ~= nil then
            prompts[#prompts + 1] = prompt
        end
        return true
    end

    local env_overrides = {
        HOME = home,
        PATH = package_bin .. ":" .. (os.getenv("PATH") or ""),
        TAM_UPGRADE_RUNNING_COMMAND = "0.30.0",
        TAM_UPGRADE_RUNNING_CORPUS = "0.31.0",
        TAM_UPGRADE_RUNNING_REVISION = "unknown",
    }

    return with_env(env_overrides, function()
        return T.with_patch(module, "stdin_isatty", function() return true end, function()
            return T.with_patch(module, "confirm", accept_preview, function()
                return T.with_patch(module, "preflight", function() end, function()
                    return T.with_patch(module, "run_bounded", fake_run, function()
                        return T.with_patch(module, "run_cmd", fake_run_cmd, function()
                            return capture_print(function()
                                return module.activate(item)
                            end)
                        end)
                    end)
                end)
            end)
        end)
    end)
end

local S = T.suite("test_upgrade")

S.test("test_semver_fixture_matrix", function()
    local raw = assert(posix.read_file(REPO .. "/tests/fixtures/upgrade/semver.json"))
    local cases = json.decode(raw)
    for i = 1, #cases do
        local c = cases[i]
        T.eq(module.compare_semver(c.older, c.newer), c.order,
            string.format("case %d: %s vs %s", i, c.older, c.newer))
    end
end)

S.test("test_invalid_versions_are_rejected", function()
    for _, ver in ipairs({ "01.0.0", "1.0", "1.0.0-01", "9223372036854775808.0.0" }) do
        T.raises(function()
            module.semver(ver)
        end, nil, "expected invalid semver: " .. ver)
    end
end)

S.test("test_version_summary_accepts_display_build_labels", function()
    local cmd, corp = module.version_summary(
        "tam command 0.29.3 (dev 518cad5)\nknowledge corpus 0.30.0 (dev 9de0735-dirty)\n"
    )
    T.eq({ cmd, corp }, { "0.29.3", "0.30.0" })
end)

S.test("test_duplicate_and_overdeep_json_are_rejected", function()
    T.raises(function()
        module.parse_json('{"status":"ok","status":"bad"}')
    end)
    local nested = "0"
    for _ = 1, 34 do
        nested = "[" .. nested .. "]"
    end
    T.raises(function()
        module.parse_json(nested)
    end)
end)

S.test("test_comparison_keeps_unknown_and_running_ahead_distinct", function()
    T.eq(module.comparison(nil, "1.0.0"), "unknown")
    T.eq(module.comparison("2.0.0", "1.9.9"), "running_ahead")
    T.eq(module.comparison("1.0.0", "1.0.0"), "same_version")
end)

S.test("test_build_manifest_requires_both_exact_dependency_pins", function()
    local manifest = {
        schema_version = 2,
        libtam_revision = string.rep("a", 40),
        tam_alot_revision = string.rep("b", 40),
        libtam_version = "0.20.7",
        dependencies = module.array({ "make" }),
    }
    local function response()
        return { content = b64encode(module.encode_json(manifest, true)) }
    end
    T.with_patch(module, "api_json", function() return response() end, function()
        T.eq(module.source_build_manifest(string.rep("c", 40), 0).tam_alot_revision, string.rep("b", 40))
    end)
    manifest.tam_alot_revision = nil
    T.with_patch(module, "api_json", function() return response() end, function()
        local err = T.raises(function()
            module.source_build_manifest(string.rep("c", 40), 0)
        end)
        T.ok(module.is_check_error(err))
    end)
end)

S.test("test_release_is_absent_before_main_exists", function()
    local calls = {}
    T.with_patch(module, "api_json", function(path, deadline, allow_404)
        calls[#calls + 1] = { path, deadline, allow_404 }
        return nil
    end, function()
        local release = module.resolve_release(nil, nil, 100)
        T.eq(release.status, "absent")
    end)
    T.eq(calls, { { "/git/ref/heads/main", 100, true } })
end)

S.test("test_release_pair_discovery_and_conflicting_alias", function()
    local sha1, sha2, main_sha = string.rep("1", 40), string.rep("2", 40), string.rep("3", 40)
    local refs = module.array({
        { ref = "refs/tags/tam-0.30.0-corpus-0.31.0", object = { type = "commit", sha = sha1 } },
        { ref = "refs/tags/tam-0.31.0-corpus-0.32.0", object = { type = "commit", sha = sha2 } },
    })
    local function api(path, _deadline, _allow_404)
        if path == "/git/ref/heads/main" then return { object = { sha = main_sha } } end
        if path:sub(1, 19) == "/git/matching-refs/" then
            return path:find("page=1", 1, true) and refs or module.array({})
        end
        if path:sub(1, 9) == "/compare/" then return { status = "ahead" } end
        error("unexpected api path: " .. tostring(path))
    end
    local vmap = {
        [sha1] = { "0.30.0", "0.31.0" },
        [sha2] = { "0.31.0", "0.32.0" },
    }
    local function versions(sha, _deadline)
        local p = assert(vmap[sha])
        return p[1], p[2]
    end
    local releases
    T.with_patch(module, "api_json", api, function()
        T.with_patch(module, "versions_at", versions, function()
            releases = module.release_inventory(100)
        end)
    end)
    local cmds = {}
    for i = 1, #releases do cmds[i] = releases[i].command end
    T.eq(cmds, { "0.30.0", "0.31.0" })
    T.eq(releases[#releases].revision, sha2)

    local sha3 = string.rep("4", 40)
    refs[#refs + 1] = { ref = "refs/tags/v0.30.0", object = { type = "commit", sha = sha3 } }
    vmap[sha3] = { "0.30.0", "0.31.0" }
    T.with_patch(module, "api_json", api, function()
        T.with_patch(module, "versions_at", versions, function()
            local err = T.raises(function()
                module.release_inventory(100)
            end)
            T.ok(module.is_check_error(err))
            T.eq(err.code, "release_conflict")
        end)
    end)
end)

S.test("test_help_and_invalid_mutation_arguments_are_offline", function()
    T.with_tempdir(function(home)
        local env = { HOME = home, PATH = os.getenv("PATH") or "", LUA_CPATH_5_5 = os.getenv("LUA_CPATH_5_5") }
        local help_run = proc.run({ (arg and arg[-1]) or "lua5.5", UPGRADE_PATH, "upgrade", "--help" }, {
            env = env,
            capture = true,
        })
        T.eq(help_run.code, 0)
        T.contains(help_run.stdout, "bounded HTTPS")

        local invalid = proc.run({ (arg and arg[-1]) or "lua5.5", UPGRADE_PATH, "switch", "--version", "1.2.3" }, {
            env = env,
            capture = true,
        })
        T.eq(invalid.code, 2)
        T.is_false(posix.exists(home .. "/.local"))
    end)
end)

S.test("test_bounded_http_reader_enforces_headers_body_and_deadline", function()
    local function bounded(ph, deadline)
        local ok, status, body = pcall(module._read_bounded, ph, deadline)
        cleanup_ph(ph)
        if not ok then error(status, 0) end
        return status, body
    end

    local good = module.spawn_pipe({ (arg and arg[-1]) or "lua5.5", "-e", 'io.stdout:write("HTTP/1.1 200 OK\\r\\n\\r\\nbody")' })
    local st, body = bounded(good, module.monotonic() + 2)
    T.eq({ st, body }, { 200, "body" })

    local headers = module.spawn_pipe({ (arg and arg[-1]) or "lua5.5", "-e", 'io.stdout:write(string.rep("x", 40000))' })
    local err1 = T.raises(function()
        bounded(headers, module.monotonic() + 2)
    end)
    T.ok(module.is_check_error(err1))
    T.eq(err1.code, "headers_too_large")

    local big = module.spawn_pipe({ (arg and arg[-1]) or "lua5.5", "-e", 'io.stdout:write("HTTP/1.1 200 OK\\r\\n\\r\\n" .. string.rep("x", 1024*1024+1))' })
    local err2 = T.raises(function()
        bounded(big, module.monotonic() + 3)
    end)
    T.ok(module.is_check_error(err2))
    T.eq(err2.code, "too_large")

    local slow = module.spawn_pipe({ (arg and arg[-1]) or "lua5.5", "-e", 'local ffi=require("ffi"); ffi.cdef"unsigned int sleep(unsigned int);"; ffi.C.sleep(3)' })
    local err3 = T.raises(function()
        bounded(slow, module.monotonic() + 0.1)
    end)
    T.ok(module.is_check_error(err3))
    T.eq(err3.code, "timeout")
end)

S.test("test_repository_root_url_has_no_trailing_slash", function()
    local urls = {}
    local function fake_spawn(argv)
        urls[#urls + 1] = argv[#argv]
        module.check_error("missing_curl", "simulated missing curl")
    end
    T.with_patch(module, "spawn_pipe", fake_spawn, function()
        local err = T.raises(function()
            module.request("")
        end)
        T.ok(module.is_check_error(err))
    end)
    T.eq(urls, { module.API })

    for _, path in ipairs({ "/", "//x", "x", "/x\n" }) do
        local err = T.raises(function()
            module.request(path)
        end)
        T.ok(module.is_check_error(err))
        T.eq(err.code, "invalid_request")
    end
end)

S.test("test_stage_check_preserves_partial_results_and_failures", function()
    local revisions = { dev = string.rep("1", 40), test = string.rep("2", 40), main = string.rep("3", 40) }
    local function api(path, _deadline, _allow_404)
        if path == "" then return { full_name = "greenermoose/tam-bud" } end
        local branch = path:match("([^/]+)$")
        if branch == "main" then module.check_error("rate_limited", "fixture limit") end
        return { object = { sha = revisions[branch] } }
    end
    local vmap = {
        [string.rep("1", 40)] = { "0.31.0", "0.32.0" },
        [string.rep("2", 40)] = { "0.29.3", "0.31.0" },
    }
    local function versions(sha, _deadline)
        local p = assert(vmap[sha])
        return p[1], p[2]
    end
    local env = {
        TAM_UPGRADE_RUNNING_COMMAND = "0.30.0",
        TAM_UPGRADE_RUNNING_CORPUS = "0.31.0",
        TAM_UPGRADE_RUNNING_REVISION = string.rep("4", 40),
        TAM_UPGRADE_RUNNING_DIRTY = "false",
    }
    local result, status
    with_env(env, function()
        T.with_patch(module, "api_json", api, function()
            T.with_patch(module, "versions_at", versions, function()
                result, status = module.check_stages(module.STAGES)
            end)
        end)
    end)
    T.eq(status, 1)
    local statuses = {}
    for i = 1, #result.stages do statuses[i] = result.stages[i].status end
    T.eq(statuses, { "available", "available", "error" })
    T.ok(result.stages[1].update_available)
    T.eq(result.stages[1].corpus_comparison, "newer")
    T.eq(result.stages[3].error, "rate_limited")
end)

S.test("test_fake_home_activation_and_rollback_keep_generation_atomic", function()
    T.with_tempdir(function(home)
        T.eq(activate_fixture(home, string.rep("1", 40)), 0)
        local current = home .. "/.local/opt/tam/current"
        local first = assert(posix.readlink(current))
        local receipts = assert(posix.listdir(home .. "/.local/state/tam-upgrade/receipts"))
        local has_json = false
        for i = 1, #receipts do
            if receipts[i]:sub(-5) == ".json" then has_json = true; break end
        end
        T.ok(has_json)

        T.eq(activate_fixture(home, string.rep("2", 40)), 0)
        T.neq(assert(posix.readlink(current)), first)

        local previous_output = "tam command 0.31.0\nknowledge corpus 0.32.0\nlibtam 0.2.0\n"
        with_env({ HOME = home }, function()
            T.with_patch(module, "run_cmd", function()
                return { returncode = 0, stdout = previous_output }
            end, function()
                local rc = capture_print(function()
                    return module.rollback()
                end)
                T.eq(rc, 0)
            end)
        end)
        T.eq(assert(posix.readlink(current)), first)
    end)
end)

S.test("test_build_preview_shows_current_target_revisions_paths_and_rollback", function()
    T.with_tempdir(function(home)
        local prompts = {}
        T.eq(activate_fixture(home, string.rep("1", 40), { prompts = prompts }), 0)
        T.eq(#prompts, 1)
        local preview = prompts[1]
        for _, expected in ipairs({
            "Current: tam 0.30.0 / corpus 0.31.0",
            "Target: tam 0.31.0 / corpus 0.32.0 (development)",
            "tam " .. string.rep("1", 40),
            "libtam 0.2.0 at c081708b5ed2c8ade4ecdf171cebc110c2cb316f",
            "Destination: " .. home .. "/.local",
            "Rollback target: " .. home .. "/packaged/bin/tam (tam 0.30.0 / corpus unknown)",
            "downloads pinned sources and runs their Makefiles",
        }) do
            T.contains(preview, expected)
        end
    end)
end)

S.test("test_failed_build_keeps_previous_current_pointer", function()
    T.with_tempdir(function(home)
        activate_fixture(home, string.rep("1", 40))
        local current = home .. "/.local/opt/tam/current"
        local before = assert(posix.readlink(current))
        local err = T.raises(function()
            activate_fixture(home, string.rep("2", 40), { fail_tam_test = true })
        end)
        T.ok(module.is_check_error(err))
        T.eq(assert(posix.readlink(current)), before)
    end)
end)

S.test("test_unowned_endpoint_and_active_lock_are_refused", function()
    local LOCK_NB = 4

    T.with_tempdir(function(home)
        local err = T.raises(function()
            activate_fixture(home, string.rep("1", 40), { preexisting = true })
        end)
        T.ok(module.is_check_error(err))
        T.eq(err.code, "ownership")
    end)

    T.with_tempdir(function(home)
        local outside = home .. "/outside"
        assert(posix.mkdir(outside))
        assert(C.symlink(outside, home .. "/.local") == 0)
        local err = T.raises(function()
            activate_fixture(home, string.rep("1", 40))
        end)
        T.ok(module.is_check_error(err))
        T.eq(err.code, "ownership")
        T.is_false(posix.exists(outside .. "/opt"))
    end)

    T.with_tempdir(function(home)
        activate_fixture(home, string.rep("1", 40))
        local current = home .. "/.local/opt/tam/current"
        local before = assert(posix.readlink(current))
        local updater = home .. "/.local/opt/tam/updater/tam-upgrade"
        assert(C.unlink(updater) == 0)
        local outside = home .. "/outside-updater"
        assert(posix.write_file(outside, "user file"))
        assert(C.symlink(outside, updater) == 0)
        local err = T.raises(function()
            activate_fixture(home, string.rep("2", 40))
        end)
        T.ok(module.is_check_error(err))
        T.eq(err.code, "ownership")
        T.eq(posix.read_file(outside), "user file")
        T.eq(assert(posix.readlink(current)), before)
    end)

    T.with_tempdir(function(home)
        local lock = home .. "/.local/state/tam-upgrade/install.lock"
        assert(posix.makedirs(posix.dirname(lock)))
        assert(posix.write_file(lock, module.LOCK_MARKER))
        local lock_fd = C.open(lock, posix.O_RDWR)
        assert(lock_fd >= 0)
        assert(C.flock(lock_fd, bit.bor(posix.LOCK_EX, LOCK_NB)) == 0)
        local ok, err = pcall(function()
            local caught = T.raises(function()
                activate_fixture(home, string.rep("1", 40))
            end)
            T.ok(module.is_check_error(caught))
            T.eq(caught.code, "locked")
        end)
        C.close(lock_fd)
        if not ok then error(err, 0) end
    end)
end)

S.test("upgrade --apply without --channel honors current_record", function()
    local saved_tty = module.stdin_isatty
    local saved_rec = module.current_record
    local saved_sel = module.selection
    local ok, err = pcall(function()
        module.stdin_isatty = function() return true end
        module.selection = function()
            error("selection should not be called when stage is missing or pinned")
        end

        module.current_record = function() return nil end
        T.eq(module.main({ "upgrade", "--apply" }), 1)

        module.current_record = function()
            return {
                stage = "release",
                pinned_release = true,
                command_version = "0.79.6",
                corpus_version = "0.152.1",
            }
        end
        T.eq(module.main({ "upgrade", "--apply" }), 0)
    end)
    module.stdin_isatty = saved_tty
    module.current_record = saved_rec
    module.selection = saved_sel
    if not ok then error(err, 0) end
end)

if arg and arg[0] and arg[0]:match("test_upgrade%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
