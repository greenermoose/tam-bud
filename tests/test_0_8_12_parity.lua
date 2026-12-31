#!/usr/bin/env lua5.5
-- tests/test_0_8_12_parity.lua: Capture and verify safe-fixture parity
-- against the Tamlinux 0.8.12 command surface (tam-bud 7e5f59c, v0.113.2).
--
-- Usage:
--   lua5.5 tests/test_0_8_12_parity.lua [--capture] [TAM_BIN]
--
-- With --capture, writes tests/fixtures/0.8.12-commands/manifest.json and
-- normalized stdout/stderr snapshots for every safe, non-mutating command.
-- Without --capture, runs the same command table against TAM_BIN (default:
-- build/tam) and verifies exit code and normalized output match the fixtures.
--
-- All commands run in isolated temporary HOME/XDG/state directories against
-- tests/fixtures/guide and never modify the host or any disk.

local here = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
local root = here .. "/.."
package.path = root .. "/tools/lib/?.lua;" .. root .. "/../libtam/lua/?.lua;" ..
    (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") ..
    "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local proc = require("tam.proc")
local json = require("tam.json")

root = posix.realpath(root) or posix.abspath(root)
local fixture_dir = posix.join(root, "tests/fixtures/0.8.12-commands")
local guide_dir = posix.join(root, "tests/fixtures/guide")
local tldr_dir = posix.join(root, "tests/fixtures/tldr")

local capture = false
local tam_bin = nil
for i = 1, #arg do
    if arg[i] == "--capture" then
        capture = true
    elseif arg[i] == "--help" or arg[i] == "-h" then
        io.stdout:write("Usage: test_0_8_12_parity.lua [--capture] [TAM_BIN]\n")
        os.exit(0)
    else
        tam_bin = posix.abspath(arg[i])
    end
end
tam_bin = tam_bin or posix.join(root, "build/tam")

local function norm_version(s, tmp)
    s = s:gsub(tmp:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"), "<TMP>")
    s = s:gsub("^(tam command )[%d%.]+ %(dev [^%)]+%)", "%1<VER>")
    s = s:gsub("^(tam command )[%d%.]+", "%1<VER>")
    s = s:gsub("\n(tam command )[%d%.]+ %(dev [^%)]+%)", "\n%1<VER>")
    s = s:gsub("\n(tam command )[%d%.]+", "\n%1<VER>")
    s = s:gsub("(Tamlinux help%s+tam )[%d%.]+ %(dev [^%)]+%)", "%1<VER>")
    s = s:gsub("(Tamlinux help%s+tam )[%d%.]+", "%1<VER>")
    s = s:gsub("(This is tam version )[%d%.]+ %(dev [^%)]+%)", "%1<VER>")
    s = s:gsub("(This is tam version )[%d%.]+", "%1<VER>")
    s = s:gsub("(tam start )[%d%.]+", "%1<VER>")
    s = s:gsub("^(libtam )[%d%.]+", "%1<LIBTAM>")
    s = s:gsub("\n(libtam )[%d%.]+", "\n%1<LIBTAM>")
    s = s:gsub("(Tamlinux cultivar )[^\n]+", "%1<CULTIVAR>")
    s = s:gsub("(knowledge corpus )[^\n]+", "%1<CORPUS>")
    s = s:gsub("(showing corpus version )[^\n]+", "%1<CORPUS>")
    s = s:gsub("(%d+/%d+ activities installed on this system%.)", "<COUNT> activities installed on this system.")
    s = s:gsub("\nv[%d%.]+\n", "\nv<VER>\n")
    s = s:gsub("\n([%s]*)[✓✗] %[", "\n%1<MARK> [")
    s = s:gsub("^(%s*)[✓✗] %[", "%1<MARK> [")
    return s
end

local function norm_common(s, tmp, mode)
    s = s:gsub("\r\n", "\n")
    s = norm_version(s, tmp)
    if mode == "go_list" then
        -- Normalize Installed yes/no column cleanly while preserving columns/order.
        local lines = {}
        for line in (s .. "\n"):gmatch("(.-)\n") do
            local l = line
            l = l:gsub("^(%S%s+%S+%s+.-)%s+yes%s+(.*)$", "%1 <I> %2")
            l = l:gsub("^(%S%s+%S+%s+.-)%s+no%s+(.*)$", "%1 <I> %2")
            -- Collapse variable padding around <I> for host-independent match.
            l = l:gsub("%s+<I>%s+", " | <I> | ")
            lines[#lines + 1] = l
        end
        if #lines > 0 and lines[#lines] == "" then table.remove(lines) end
        s = table.concat(lines, "\n") .. (s:sub(-1) == "\n" and "\n" or "")
    elseif mode == "go_check" then
        s = s:gsub("^( %s*[✓✗] %[)", " <M> [")
        s = s:gsub("\n( %s*[✓✗] %[)", "\n <M> [")
    elseif mode == "first_line" then
        s = (s:match("^([^\n]*)\n?") or "") .. "\n"
    elseif mode == "grow_help" then
        -- tam 0.120.0 added `tam grow size`; compare all 0.8.12 lines as subset.
        -- Keep full normalized stdout for fixture; check mode handles superset.
    elseif mode == "presence_only" then
        -- Host-dependent output (e.g., wipe --list disks, look hardware):
        -- verify exit code and non-empty / header stability only.
        s = (s:match("^([^\n]*)\n?") or "") .. "\n"
    elseif mode == "non_empty" then
        s = (#s > 0) and "<NON_EMPTY>\n" or "<EMPTY>\n"
    end
    return s
end

local function make_cases(tmp)
    local stub_missing = tmp .. "/missing-file-for-where"
    local stdin_html = "<!DOCTYPE html><html><head><title>Fixture</title></head><body><h1>Hello</h1><p>Parity check.</p></body></html>\n"
    return {
        { id = "bare", argv = {} },
        { id = "help_flag", argv = { "--help" } },
        { id = "help_short", argv = { "-h" } },
        { id = "help_word", argv = { "help" } },
        { id = "terse", argv = { "--terse" } },
        { id = "terse_help", argv = { "--terse", "--help" } },
        { id = "verbose", argv = { "--verbose" } },
        { id = "verbose_help", argv = { "--verbose", "--help" } },
        { id = "help_topic_example", argv = { "help", "show" } },
        { id = "help_topic_grow", argv = { "help", "grow" } },
        { id = "help_topic_wipe", argv = { "help", "wipe" } },
        { id = "help_topic_search", argv = { "help", "nonexistent-parity-token" }, expect_rc = 1 },
        { id = "version_long", argv = { "--version" } },
        { id = "version_short_v", argv = { "-v" } },
        { id = "version_short_V", argv = { "-V" } },
        { id = "unknown_arg", argv = { "--no-such-flag-parity" }, expect_rc = 2 },
        { id = "show_pipe", argv = { "show", "--pipe" } },
        { id = "show_page_pipe", argv = { "show", "shell/pipelines.html", "--pipe" } },
        { id = "show_stdin_pipe", argv = { "show", "-", "--pipe" }, stdin = stdin_html },
        { id = "show_missing_id", argv = { "show", "no-such-id-parity", "--pipe" }, expect_rc = 3 },
        { id = "hi_pipe", argv = { "hi", "--pipe" } },
        { id = "hello_pipe", argv = { "hello", "--pipe" } },
        { id = "welcome_pipe", argv = { "welcome", "--pipe" } },
        { id = "search_pipe", argv = { "search", "pipelines", "--pipe" } },
        { id = "search_json", argv = { "search", "pipelines", "--json" } },
        { id = "search_help", argv = { "search", "--help" } },
        { id = "explain_help", argv = { "explain", "--help" } },
        { id = "explain_topics_pipe", argv = { "explain", "topics", "--pipe" } },
        { id = "explain_topic_pipe", argv = { "explain", "pipelines", "--pipe" } },
        { id = "whatis_topic_pipe", argv = { "whatis", "pipelines", "--pipe" } },
        { id = "man_help", argv = { "man", "--help" } },
        { id = "info_help", argv = { "info", "--help" } },
        { id = "tldr_help", argv = { "tldr", "--help" } },
        { id = "archwiki_help", argv = { "archwiki", "--help" } },
        { id = "ask_help", argv = { "ask", "--help" } },
        { id = "go_help", argv = { "go", "--help" } },
        { id = "start_help", argv = { "start", "--help" } },
        { id = "start_version", argv = { "start", "--version" } },
        { id = "go_list", argv = { "go", "--list" }, norm = "go_list" },
        { id = "start_list", argv = { "start", "--list" }, norm = "go_list" },
        { id = "go_check", argv = { "go", "--check" }, norm = "go_check" },
        { id = "run_help", argv = { "run", "--help" } },
        { id = "run_stub", argv = { "run", "tam-parity-stub", "arg1", "arg2" } },
        { id = "run_missing", argv = { "run", "no-such-parity-cmd" }, expect_rc = 127 },
        { id = "run_slash", argv = { "run", "bad/name" }, expect_rc = 2 },
        { id = "grow_help", argv = { "grow", "--help" }, norm = "grow_help", allow_superset_lines = true },
        { id = "install_help", argv = { "install", "--help" } },
        { id = "install_bare", argv = { "install" } },
        { id = "install_bad", argv = { "install", "bad-sub-parity" }, expect_rc = 2 },
        { id = "chop_help", argv = { "chop", "--help" } },
        { id = "rollback_help", argv = { "rollback", "--help" } },
        { id = "uninstall_help", argv = { "uninstall", "--help" } },
        { id = "uninstall_dry", argv = { "uninstall", "--root", tmp .. "/empty-root" } },
        { id = "upgrade_help", argv = { "upgrade", "--help" }, use_source_helper = true },
        { id = "switch_help", argv = { "switch", "--help" }, use_source_helper = true },
        { id = "look_help", argv = { "look", "--help" } },
        { id = "inspect_help", argv = { "inspect", "--help" } },
        { id = "look_terse", argv = { "look", "--pipe" }, norm = "first_line" },
        { id = "check_help", argv = { "check", "--help" } },
        { id = "where_help", argv = { "where", "--help" } },
        { id = "where_usage", argv = { "where" }, expect_rc = 2 },
        { id = "where_missing", argv = { "where", stub_missing }, norm = "non_empty", ignore_rc = true },
        { id = "wipe_help", argv = { "wipe", "--help" } },
        { id = "wipe_list", argv = { "wipe", "--list" }, norm = "non_empty" },
    }
end

local function write_file(path, content)
    assert(posix.write_file(path, content))
end

local function run_case(case, env, tmp)
    local cmd = { tam_bin }
    for _, a in ipairs(case.argv) do cmd[#cmd + 1] = a end
    local res = proc.run(cmd, {
        env = env,
        stdin = case.stdin,
        capture = true,
        check = false,
    })
    local out = norm_common(res.stdout or "", tmp, case.norm)
    local err = norm_common(res.stderr or "", tmp, case.norm == "presence_only" and nil or case.norm)
    return { rc = res.code, stdout = out, stderr = err }
end

local function lines_of(s)
    local t = {}
    for line in (s .. "\n"):gmatch("(.-)\n") do t[#t + 1] = line end
    if #t > 0 and t[#t] == "" then table.remove(t) end
    return t
end

local function is_line_superset(expected, actual)
    local have = {}
    for _, l in ipairs(lines_of(actual)) do have[l] = true end
    for _, l in ipairs(lines_of(expected)) do
        if not have[l] then return false, l end
    end
    return true
end

local tmp = assert(posix.mkdtemp("tam-parity-"))
local ok, run_err = pcall(function()
    local home = tmp .. "/home"
    local config = tmp .. "/config"
    local state = tmp .. "/state"
    local cache = tmp .. "/cache"
    local cult_bin = tmp .. "/cultivar-bin"
    local empty_root = tmp .. "/empty-root"
    assert(posix.makedirs(home))
    assert(posix.makedirs(config))
    assert(posix.makedirs(state))
    assert(posix.makedirs(cache))
    assert(posix.makedirs(cult_bin))
    assert(posix.makedirs(empty_root .. "/var/lib/tamlinux"))

    local stub = cult_bin .. "/tam-parity-stub"
    write_file(stub, "#!/bin/sh\nprintf 'stub:%s\\n' \"$*\"\n")
    assert(posix.chmod(stub, tonumber("755", 8)))

    local env = {
        PATH = "/usr/bin:/bin",
        LC_ALL = "C.UTF-8",
        TERM = "dumb",
        NO_COLOR = "1",
        HOME = home,
        XDG_CONFIG_HOME = config,
        XDG_STATE_HOME = state,
        XDG_CACHE_HOME = cache,
        TAM_KNOWLEDGE_DIR = guide_dir,
        TAM_TLDR_DIR = tldr_dir,
        TAM_STATE_DIR = state .. "/tamlinux",
        TAM_CULTIVAR_BIN = cult_bin,
    }
    assert(posix.makedirs(env.TAM_STATE_DIR))

    local cases = make_cases(tmp)

    if capture then
        posix.rmtree(fixture_dir)
        assert(posix.makedirs(fixture_dir))
        local manifest = {
            baseline_version = "Tamlinux 0.8.12",
            tam_bud_commit = "7e5f59c0c7ff22867720ec2104a33d71c7c5e5f4",
            tam_bud_version = "0.113.2",
            libtam_commit = "80e9fd0e86d216493242403024ed9e56ced6110a",
            libtam_version = "0.30.3",
            cases = {},
        }
        for _, case in ipairs(cases) do
            local r = run_case(case, env, tmp)
            if case.expect_rc and r.rc ~= case.expect_rc then
                error(string.format("capture %s: expected rc %d, got %d (stderr=%q)",
                    case.id, case.expect_rc, r.rc, r.stderr))
            end
            write_file(posix.join(fixture_dir, case.id .. ".out"), r.stdout)
            write_file(posix.join(fixture_dir, case.id .. ".err"), r.stderr)
            manifest.cases[#manifest.cases + 1] = {
                id = case.id,
                argv = case.argv,
                rc = r.rc,
                norm = case.norm,
                ignore_rc = case.ignore_rc or false,
                allow_superset_lines = case.allow_superset_lines or false,
                has_stdin = case.stdin ~= nil,
            }
        end
        write_file(posix.join(fixture_dir, "manifest.json"),
            json.encode(manifest, { pretty = true, sort_keys = true }) .. "\n")
        io.stdout:write(string.format("Captured %d 0.8.12 baseline cases into %s\n",
            #cases, fixture_dir))
        return
    end

    local manifest_text = assert(posix.read_file(posix.join(fixture_dir, "manifest.json")),
        "missing 0.8.12 parity manifest; run with --capture first")
    local manifest = json.decode(manifest_text)
    local by_id = {}
    for _, c in ipairs(manifest.cases) do by_id[c.id] = c end

    local passed, failed = 0, 0
    for _, case in ipairs(cases) do
        local exp = by_id[case.id]
        if not exp then
            io.stderr:write("FAIL " .. case.id .. ": missing fixture entry\n")
            failed = failed + 1
        else
            local exp_out = assert(posix.read_file(posix.join(fixture_dir, case.id .. ".out")))
            local exp_err = assert(posix.read_file(posix.join(fixture_dir, case.id .. ".err")))
            local got = run_case(case, env, tmp)
            local errs = {}
            if not exp.ignore_rc and got.rc ~= exp.rc then
                errs[#errs + 1] = string.format("rc %d != %d", got.rc, exp.rc)
            end
            if exp.allow_superset_lines then
                local sup_ok, missing = is_line_superset(exp_out, got.stdout)
                if not sup_ok then
                    errs[#errs + 1] = string.format("stdout missing line %q", missing)
                end
            elseif got.stdout ~= exp_out then
                errs[#errs + 1] = "stdout differs"
            end
            if got.stderr ~= exp_err then
                errs[#errs + 1] = "stderr differs"
            end
            if #errs == 0 then
                passed = passed + 1
            else
                failed = failed + 1
                io.stderr:write(string.format("FAIL %s: %s\n", case.id, table.concat(errs, "; ")))
                if got.stdout ~= exp_out then
                    io.stderr:write("  expected stdout: " .. string.format("%q", exp_out:sub(1, 200)) .. "\n")
                    io.stderr:write("  got stdout:      " .. string.format("%q", got.stdout:sub(1, 200)) .. "\n")
                end
                if got.stderr ~= exp_err then
                    io.stderr:write("  expected stderr: " .. string.format("%q", exp_err:sub(1, 200)) .. "\n")
                    io.stderr:write("  got stderr:      " .. string.format("%q", got.stderr:sub(1, 200)) .. "\n")
                end
            end
        end
    end
    io.stdout:write(string.format("0.8.12 parity: %d passed, %d failed (of %d)\n",
        passed, failed, #cases))
    if failed > 0 then os.exit(1) end
end)

posix.rmtree(tmp)
if not ok then
    io.stderr:write("FAIL: " .. tostring(run_err) .. "\n")
    os.exit(1)
end
