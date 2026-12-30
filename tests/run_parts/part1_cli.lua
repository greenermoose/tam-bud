-- tests/run_parts/part1_cli.lua: CLI basics, --help/--version, welcome/isolation,
-- tam:topics/hubs/paths, show & browse (lines 42-486 of run.sh).

local posix = require("tam.posix")
local re = require("tam.re")

local ANSI_RE = re.compile([[\x1b(?:\[[0-9;?]*[ -/]*[@-~]|\([A-Z0-9])]])

local function pty_until(pty, marker, timeout)
    local out = {}
    local deadline = posix.monotonic() + (timeout or 3.0)
    while posix.monotonic() < deadline do
        local chunk = pty:read_available(0.25, 0.03)
        if #chunk > 0 then
            out[#out + 1] = chunk
            local joined = table.concat(out)
            if joined:find(marker, 1, true) then return joined end
        end
    end
    error("timed out waiting for " .. string.format("%q", marker) .. " in:\n" .. table.concat(out):sub(1, 500), 0)
end

return function(H)
    -- Bare invocation: exit 0, useful output, no state written.
    local bare = H.assert_ok(H.iso_tam({}), "bare tam failed")
    if bare.stdout == "" then H.fail("bare tam produced no output") end
    if #posix.walk_files(H.tmp) > 0 then
        H.fail("bare tam wrote state under an isolated home")
    end
    H.pass("bare invocation prints an introduction and writes no state")

    -- Additive parent column & legacy ten-column index
    local compat = H.tmp .. "/index-compat"
    posix.makedirs(compat .. "/shell")
    posix.copy_file(H.knowledge .. "/terminal/shell/pipelines.html", compat .. "/shell/pipelines.html")
    posix.copy_file(H.knowledge .. "/index.html", compat .. "/index.html")
    local idx_tsv = "topic\tpath\ttitle\tsummary\tkeywords\tlevel\ttrack\tprereqs\trev\tupdated\n" ..
        "pipelines\tshell/pipelines.html\tPipelines\tSummary\tpipes\tbeginner\tuse\t\t7\t2026-10-18 10:25\n"
    posix.write_file(compat .. "/index.tsv", idx_tsv)
    posix.write_file(compat .. "/index.parents.tsv", "path\tparent\nshell/pipelines.html\tshell/index.html\n")
    local ext = H.assert_ok(H.tam({ "show", "shell/pipelines", "--pipe" }, { env = H.env({ TAM_KNOWLEDGE_DIR = compat }) }))
    H.assert_has(ext.stdout, "Rev 7 Last updated 2026-10-18 10:25", "parent sidecar changed legacy updated metadata")
    posix.unlink(compat .. "/index.parents.tsv")
    local leg = H.assert_ok(H.tam({ "show", "shell/pipelines", "--pipe" }, { env = H.env({ TAM_KNOWLEDGE_DIR = compat }) }))
    H.assert_has(leg.stdout, "Rev 7 Last updated 2026-10-18 10:25", "legacy ten-column index no longer loads")
    H.pass("additive and legacy index columns preserve existing page metadata")

    -- Piped revision stamp appears exactly once
    local rev_r = H.assert_ok(H.tam({ "show", "--pipe", "revision" }, {
        env = H.env({ TAM_KNOWLEDGE_DIR = H.root .. "/tests/fixtures/revision" }),
    }))
    local rev_matches = re.findall([[^Rev 3 Last updated 2026-11-16 10:00$]], rev_r.stdout, re.M)
    H.assert_eq(#rev_matches, 1, "piped page lost its revision stamp")
    H.pass("piped text carries the revision stamp exactly once")

    -- Help, --terse, --verbose
    local help_out = H.assert_ok(H.tam({ "--help" })).stdout
    H.assert_has(help_out, "Usage:", "--help is missing usage")
    if H.line_count(help_out) > 35 then H.fail("--help exceeds 35 lines") end
    H.assert_eq(H.tam({ "-h" }).stdout, help_out, "-h differs from --help")
    H.assert_eq(H.tam({ "help" }).stdout, help_out, "help differs from --help")
    H.assert_eq(H.tam({}).stdout, help_out, "bare tam differs from --help")
    H.assert_has(H.assert_ok(H.tam({ "help", "go" })).stdout, "--list", "go help")

    local terse = H.assert_ok(H.tam({ "--terse" })).stdout
    H.assert_has(terse, "Essential Subcommands:", "--terse missing Essential Subcommands")
    if H.line_count(terse) > 15 then H.fail("--terse exceeds 15 lines") end
    H.assert_eq(H.tam({ "--help", "--terse" }).stdout, terse, "--terse differs from --help --terse")
    H.assert_eq(H.tam({ "help", "--terse" }).stdout, terse, "--terse differs from help --terse")

    local verb = H.assert_ok(H.tam({ "--verbose" })).stdout
    H.assert_has(verb, "TAM_KNOWLEDGE_DIR", "--verbose missing environment")
    H.assert_eq(H.tam({ "--help", "--verbose" }).stdout, verb, "--verbose differs from --help --verbose")
    H.assert_eq(H.tam({ "help", "--verbose" }).stdout, verb, "--verbose differs from help --verbose")
    H.pass("--help, -h, help, --terse, and --verbose")

    -- Version
    local corpus_version = H.trim(posix.read_file(H.knowledge .. "/version") or "")
    local ver_out = H.assert_ok(H.tam({ "--version" })).stdout
    H.assert_re(ver_out, "^tam command " .. re.escape(H.EXPECTED_COMMAND_VERSION), "--version missing command version", re.M)

    -- An interrupted update, in a /var/lib of this test's own.
    local function interrupted(command)
        return H.run({ "unshare", "-rm", "/bin/sh", "-c", "mount -t tmpfs none /var/lib && mkdir /var/lib/tamlinux"
            .. " && echo '{}' >/var/lib/tamlinux/pending.json && \"$0\" " .. command, H.TAM })
    end
    local refused = interrupted("--version")
    H.assert_fail(refused, "tam refuses during an interrupted update")
    H.assert_has(refused.stderr, "tam grow resume --apply", "the refusal names the way forward")
    H.assert_has(refused.stderr, "tam grow rollback --apply", "the refusal names the way back")
    for _, command in ipairs({ "grow --help", "rollback --help" }) do
        local allowed = interrupted(command)
        H.assert_ok(allowed, "tam " .. command .. " runs during an interrupted update")
        H.assert_has(allowed.stdout, "--apply", "tam " .. command .. " prints its help")
    end

    H.assert_ok(H.run({ (arg and arg[-1]) or "lua5.5", H.here .. "/test_bundle_identity.lua" }, { env = H.env({ TAM_TEST_BIN = H.TAM }), cwd = H.root }), "bundle identity and ownership")
    H.assert_ok(H.run({ (arg and arg[-1]) or "lua5.5", H.here .. "/test_documentation.lua" }, { cwd = H.root }), "optional documentation and native identity")

    H.assert_re(ver_out, "^knowledge corpus " .. re.escape(corpus_version), "--version missing corpus version", re.M)
    H.assert_has(ver_out, "knowledge corpus", "--version missing knowledge corpus")
    H.assert_has(ver_out, "libtam", "--version missing libtam")
    H.assert_eq(H.tam({ "-v" }).stdout, ver_out, "-v differs from --version")
    H.assert_eq(H.tam({ "-V" }).stdout, ver_out, "-V differs from --version")
    H.assert_fail(H.tam({ "-v", "extra" }), "-v with extra args exited 0")
    H.assert_has(H.iso_tam({ "--version" }).stdout, "unavailable", "missing cultivar metadata note")
    H.pass("--version, -v, and -V")

    -- Wipe help and --list
    local wipe_help = H.assert_ok(H.iso_tam({ "wipe", "--help" }), "tam wipe --help failed").stdout
    H.assert_re(wipe_help, "^usage: tam wipe", "wipe usage missing", re.M)
    H.assert_has(wipe_help, "--review", "wipe review option missing")
    H.assert_ok(H.iso_tam({ "wipe", "--list" }), "tam wipe --list failed")
    H.pass("wipe help and --list are available offline")

    -- Grow help
    local grow_help = H.assert_ok(H.iso_tam({ "grow", "--help" }), "tam grow --help failed").stdout
    H.assert_has(grow_help, "--cultivar", "grow --cultivar option missing")
    H.pass("grow help documents --cultivar")

    -- tam look
    local look_out = H.assert_ok(H.iso_tam({ "look", "--pipe" }), "tam look --pipe failed").stdout
    H.assert_has(look_out, "Host Information:", "tam look missing Host Information")
    H.assert_has(look_out, "Hardware Information:", "tam look missing Hardware Information")
    local look_json = H.assert_ok(H.iso_tam({ "look", "--json" }), "tam look --json failed").stdout
    H.assert_has(look_json, '"source": "tam look"', "tam look --json missing source")
    H.assert_has(look_json, '"hardware":', "tam look --json missing hardware")
    H.pass("tam look reports host and hardware information")

    -- tam start
    local start_help = H.assert_ok(H.iso_tam({ "start", "--help" }), "tam start --help failed").stdout
    H.assert_has(start_help, "Usage: tam start", "tam start usage missing")
    local sm_env = { START_MENU = H.root .. "/data/start/menu.json" }
    local start_list = H.assert_ok(H.iso_tam({ "start", "--list" }, { extra_env = sm_env }), "tam start --list failed").stdout
    H.assert_has(start_list, "tam-guide", "tam start --list missing tam-guide")
    local start_check = H.assert_ok(H.iso_tam({ "start", "--check" }, { extra_env = sm_env }), "tam start --check failed").stdout
    H.assert_has(start_check, "activities installed", "tam start --check missing summary")
    H.pass("tam start --help, --list, and --check work offline")

    -- Upgrade and switch help
    local upg_help = H.assert_ok(H.iso_tam({ "upgrade", "--help" }), "tam upgrade --help failed").stdout
    H.assert_has(upg_help, "Usage: tam upgrade", "upgrade help missing usage")
    local sw_help = H.assert_ok(H.iso_tam({ "switch", "--help" }), "tam switch --help failed").stdout
    H.assert_has(sw_help, "tam switch --rollback", "switch help missing rollback")
    for _, d in ipairs({ H.home, H.config, H.state }) do
        if posix.exists(d) and #posix.walk_files(d) > 0 then
            H.fail("upgrade help wrote state under isolated home")
        end
    end
    H.assert_eq(H.iso_tam({ "upgrade", "--apply", "--json" }).code, 2, "upgrade conflicting options should exit 2")
    H.assert_eq(H.iso_tam({ "switch", "--version", "1.2.3" }).code, 2, "switch version without release should exit 2")
    for _, d in ipairs({ H.home, H.config, H.state }) do
        if posix.exists(d) and #posix.walk_files(d) > 0 then
            H.fail("invalid upgrade invocation wrote state")
        end
    end
    H.pass("upgrade and switch help are offline; invalid mutations fail before writes")

    -- Decoupled corpus version
    local mock_c = H.tmp .. "/mock_corpus"
    posix.makedirs(mock_c)
    posix.write_file(mock_c .. "/version", "0.99.1\n")
    posix.write_file(mock_c .. "/.build_id", "mock789\n")
    posix.write_file(mock_c .. "/index.html", "")
    local mc_env = H.env({ TAM_KNOWLEDGE_DIR = mock_c })
    H.assert_has(H.tam({ "--version" }, { env = mc_env }).stdout, "knowledge corpus 0.99.1 (dev mock789)")
    H.assert_has(H.tam({}, { env = mc_env }).stdout, "showing corpus version 0.99.1 (dev mock789)")
    posix.unlink(mock_c .. "/version")
    H.assert_has(H.tam({ "--version" }, { env = mc_env }).stdout, "knowledge corpus unversioned")
    H.pass("decoupled corpus version resolution")

    -- Cultivar version resolution
    H.assert_has(H.iso_tam({ "--version" }, { extra_env = { TAMLINUX_VERSION = "9.9.9" } }).stdout, "9.9.9")
    posix.makedirs(H.config .. "/tamlinux")
    posix.write_file(H.config .. "/tamlinux/version", "7.7.7\n")
    H.assert_has(H.iso_tam({ "--version" }, { extra_env = { TAMLINUX_VERSION = "9.9.9" } }).stdout, "7.7.7")
    posix.write_file(H.config .. "/tamlinux/cultivar", "Incipiens\n")
    H.assert_re(H.iso_tam({ "--version" }).stdout, "^Tamlinux cultivar Incipiens 7\\.7\\.7$", "--version missing cultivar name", re.M)
    posix.unlink(H.config .. "/tamlinux/cultivar")
    H.assert_re(H.iso_tam({ "--version" }).stdout, "^Tamlinux cultivar 7\\.7\\.7$", "--version without name file", re.M)
    H.pass("cultivar version resolution")

    -- Piped output free of escapes
    for _, args in ipairs({
        {}, { "--help" }, { "explain" }, { "explain", "pipelines", "--pipe" },
        { "install" }, { "inspect" }, { "check" },
    }) do
        local r = H.tam(args)
        H.assert_not_has(r.stdout, "\x1b", "output contains escape sequences for " .. table.concat(args, " "))
    end
    H.pass("piped output has no control sequences")

    -- Argument errors
    local nope = H.tam({ "--nope" }, { merge_stderr = true })
    H.assert_fail(nope, "unknown argument exited 0")
    H.assert_has(nope.stdout, "help", "error does not point to --help")
    local extra = H.tam({ "--help", "extra" }, { merge_stderr = true })
    H.assert_fail(extra, "extra arguments exited 0")
    H.assert_has(extra.stdout:lower(), "too many", "no message for extra arguments")
    H.pass("argument errors")

    -- Welcome
    local w_fix = H.root .. "/tests/fixtures/guide"
    local w_state = H.tmp .. "/welcome_state"
    local w_env = H.env({ TAM_KNOWLEDGE_DIR = w_fix, HOME = H.tmp .. "/w_home", XDG_STATE_HOME = w_state })
    local w_exp = H.assert_ok(H.tam({ "show", "--pipe", "welcome" }, { env = w_env })).stdout
    local w_out = H.assert_ok(H.tam({ "welcome", "--pipe" }, { env = w_env })).stdout
    if w_exp == "" or w_out ~= w_exp then H.fail("welcome did not render the fixture page") end
    H.assert_not_has(w_out, "\x1b", "welcome contains escape sequences")
    local seen_file = w_state .. "/tamlinux/tam/welcome_seen"
    if not posix.is_file(seen_file) then H.fail("welcome did not create tamlinux/tam/welcome_seen") end
    if posix.exists(w_state .. "/tamlinux/welcome_seen") then H.fail("welcome wrote retired top-level welcome_seen") end
    H.assert_re(posix.read_file(seen_file) or "", "^[0-9]{4}-[0-9]{2}-[0-9]{2}T", "welcome_seen missing timestamp")
    H.assert_fail(H.tam({ "welcome", "extra" }, { env = w_env }), "welcome with extra args exited 0")
    H.pass("welcome displays orientation and records welcome_seen")

    for _, alias in ipairs({ "hello", "hi" }) do
        H.assert_eq(H.tam({ alias, "--pipe" }, { env = w_env }).stdout, w_out, "tam " .. alias .. " did not render welcome")
    end
    H.pass("hello and hi aliases for welcome")

    -- State isolation
    local iso_st = H.tmp .. "/iso_state"
    local ie = H.env({ HOME = H.tmp .. "/iso_home", XDG_STATE_HOME = iso_st })
    for _, args in ipairs({
        {}, { "show", "--pipe" }, { "--help" }, { "help" }, { "--version" },
        { "explain" }, { "explain", "pipelines", "--pipe" }, { "explain", "nonexistent" },
        { "search", "pipelines" }, { "install" }, { "inspect" }, { "check" },
        { "install", "--help" }, { "man", "--help" },
    }) do
        H.tam(args, { env = ie })
    end
    if posix.exists(iso_st) and #posix.walk_files(iso_st) > 0 then
        H.fail("isolated commands wrote state under " .. iso_st)
    end
    H.pass("state isolation: bare, show, help, version, search, explain, inspect, check, install, man do not touch welcome_seen")

    -- Show subcommand & stable IDs
    local fix_env = H.env({ TAM_KNOWLEDGE_DIR = w_fix })
    H.assert_has(H.tam({ "show", "--pipe" }, { env = fix_env }).stdout, "Fixture Guide")
    H.assert_has(H.tam({ "show", "welcome", "--pipe" }, { env = fix_env }).stdout, "Fixture Welcome")

    local sh_stable = H.assert_ok(H.tam({ "show", "shadow-path", "--pipe" }, { env = fix_env })).stdout
    H.assert_has(sh_stable, "FIXTURE_STABLE_ID")
    H.assert_not_has(sh_stable, "FIXTURE_SHADOW_PATH")

    local sh_kw = H.assert_ok(H.tam({ "show", "keyword-shadow", "--pipe" }, { env = fix_env })).stdout
    H.assert_has(sh_kw, "FIXTURE_KEYWORD_SHADOW")
    H.assert_not_has(sh_kw, "Topic Guide: keyword-shadow")

    local sh_amb = H.assert_ok(H.tam({ "show", "ambiguous-id", "--pipe" }, { env = fix_env })).stdout
    H.assert_has(sh_amb, "Topic Guide: ambiguous-id")
    H.assert_has(sh_amb, "ambiguous-a.html")
    H.assert_has(sh_amb, "ambiguous-b.html")

    local miss_id = H.tam({ "show", "no-such-id", "--pipe" }, { env = fix_env, merge_stderr = true })
    H.assert_eq(miss_id.code, 3, "stable ID miss expected exit 3")
    H.assert_has(miss_id.stdout, "no guide page or stable ID named 'no-such-id' (not found)")
    H.assert_has(miss_id.stdout, "Try 'tam search no-such-id' for related pages.")

    local miss_p = H.tam({ "show", "missing/page", "--pipe" }, { env = fix_env, merge_stderr = true })
    H.assert_eq(miss_p.code, 1, "guide path miss expected exit 1")
    H.assert_has(miss_p.stdout, "guide page not found: missing/page.html")

    -- tam:topics
    local sh_topics = H.assert_ok(H.tam({ "show", "topics", "--pipe" })).stdout
    H.assert_re(sh_topics, "^Topic .*Covers", "tam show topics table missing", re.M)
    H.assert_not_has(sh_topics, "Topics A to Z")
    H.assert_not_has(sh_topics, "Every topic tam can explain")
    H.assert_has(sh_topics, "Showing all text")
    local tline2 = sh_topics:match("^[^\n]*\n([^\n]*)")
    H.assert_eq(tline2, "", "tam show topics needs a blank line after breadcrumb")
    H.assert_eq(H.tam({ "show", "tam:topics", "--pipe" }).stdout, sh_topics)

    -- live-corpus: the topics view is generated from the corpus index, not a fixture page
    local pty = H.pty_run({ "show", "topics" }, { rows = 8, cols = 80, env = H.env({ NO_COLOR = "" }) })
    local ok1, e1 = pcall(function()
        local raw = pty_until(pty, "Covers")
        local plain = ANSI_RE:sub("", raw)
        local p_crumb = assert(plain:find("Guide > Topics", 1, true))
        local p_lb = assert(plain:find("Showing all text", 1, true))
        local p_cov = assert(plain:find("Covers", 1, true))
        local p_tz = plain:find("Topics A to Z", 1, true)
        if p_tz and p_tz <= p_cov then H.fail("Topics A to Z appeared before Covers") end
        H.assert_not_has(plain, "Every topic tam can explain")
        if not (p_crumb < p_lb and p_lb < p_cov) then H.fail("tam:topics Lb order wrong") end
    end)
    pcall(function() pty:write("q") end); pty:close(2.0)
    if not ok1 then H.fail(e1) end
    H.pass("tam:topics shows Lb between breadcrumb and table")

    -- tam:hubs
    local sh_hubs = H.assert_ok(H.tam({ "show", "hubs", "--pipe" })).stdout
    H.assert_has(sh_hubs, "Browse hubs")
    H.assert_not_has(sh_hubs, "Subject Hubs in Your Tamlinux User Guide")
    H.assert_has(sh_hubs, "Hubs are the subject homes")
    H.assert_has(sh_hubs, "Using your system")
    H.assert_has(sh_hubs, "Understanding computing")
    H.assert_eq(H.tam({ "show", "tam:hubs", "--pipe" }).stdout, sh_hubs)

    -- live-corpus: the hubs view is generated from the corpus index, not a fixture page
    pty = H.pty_run({ "show", "hubs" }, { rows = 14, cols = 80, env = H.env({ NO_COLOR = "" }) })
    local ok2, e2 = pcall(function()
        local closed = pty_until(pty, "[+] You may want to know... (-> to show)")
        H.assert_not_has(closed, "Hubs are the subject homes")
        H.assert_not_has(closed, "Subject Hubs in Your Tamlinux User Guide")
        H.assert_has(closed, "Using your system")
        pty:write("r")
        local opened = pty_until(pty, "[-] You may want to know... (<- to hide)")
        H.assert_has(opened, "Hubs are the subject homes")
        pty:write("a")
        pty_until(pty, "[+] You may want to know... (-> to show)")
    end)
    pcall(function() pty:write("q") end); pty:close(2.0)
    if not ok2 then H.fail(e2) end
    H.pass("tam:hubs intro is a toggleable first-time aside")

    -- tam:paths
    local sh_paths = H.assert_ok(H.tam({ "show", "paths", "--pipe" })).stdout
    H.assert_has(sh_paths, "Learning Paths")
    H.assert_has(sh_paths:gsub("%s+", " "),
        "Learning paths are short courses you can follow at your own pace. Each one tells you what you will be able to do, what you need first, and about how long it takes, then walks you through a few pages with checkpoints and a final task. Choose the outcome you want; the Guide keeps your place when a page belongs to more than one path.")
    H.assert_not_has(sh_paths, "Learn step by step")
    H.assert_has(sh_paths, "Showing all text")
    H.assert_eq(sh_paths:match("^[^\n]*\n([^\n]*)"), "", "tam show paths needs blank line after breadcrumb")
    H.assert_eq(H.tam({ "show", "tam:paths", "--pipe" }).stdout, sh_paths)

    -- live-corpus: the paths view is generated from the corpus index, not a fixture page
    pty = H.pty_run({ "show", "paths" }, { rows = 8, cols = 80, env = H.env({ NO_COLOR = "" }) })
    local ok3, e3 = pcall(function()
        local raw = pty_until(pty, "Learning paths are short courses")
        local plain = ANSI_RE:sub("", raw)
        local p_c = assert(plain:find("Guide > Learning Paths", 1, true))
        local p_lb = assert(plain:find("Showing all text", 1, true))
        local p_in = assert(plain:find("Learning paths are short courses", 1, true))
        H.assert_not_has(plain, "Learn step by step")
        if not (p_c < p_lb and p_lb < p_in) then H.fail("tam:paths Lb order wrong") end
    end)
    pcall(function() pty:write("q") end); pty:close(2.0)
    if not ok3 then H.fail(e3) end
    H.pass("tam:paths shows Lb between breadcrumb and intro")

    -- page:, tam:keywords, tam:explain, stdin HTML, colspan, align, retired browse
    H.assert_eq(
        H.assert_ok(H.tam({ "show", "page:shell/pipelines", "--pipe" }, { env = fix_env })).stdout,
        H.assert_ok(H.tam({ "show", "shell/pipelines", "--pipe" }, { env = fix_env })).stdout
    )
    H.assert_ok(H.tam({ "show", "tam:keywords", "--pipe" }, { env = fix_env }))
    H.assert_ok(H.tam({ "show", "tam:explain?topic=pipelines", "--pipe" }, { env = fix_env }))
    local empty_p = H.tam({ "show", "page:", "--pipe" }, { env = fix_env, merge_stderr = true })
    H.assert_eq(empty_p.code, 2)
    H.assert_has(empty_p.stdout, "missing guide page after 'page:'")

    local stdin_html = '<h1>Custom HTML</h1><dl><dt>Alpha</dt><dd>First letter</dd></dl><table><tr><th>Name</th><th>Value</th></tr><tr><td>Foo</td><td>Bar</td></tr></table>\n'
    local sh_st = H.assert_ok(H.tam({ "show", "-", "--pipe" }, { stdin = stdin_html })).stdout
    H.assert_has(sh_st, "Custom HTML")
    H.assert_has(sh_st, "First letter")
    H.assert_has(sh_st, "Name  Value")
    H.assert_has(sh_st, "----  -----")
    H.assert_has(sh_st, "Foo   Bar")

    local cs_html = '<table><tr><th>Key</th><th>Context</th><th>Action</th></tr><tr><td colspan="2">Right Arrow (or f / j)</td><td>Follow active link</td></tr><tr><td>Tab</td><td>Anywhere</td><td>Select next link</td></tr></table>\n'
    local sh_cs = H.assert_ok(H.tam({ "show", "-", "--pipe" }, { stdin = cs_html })).stdout
    H.assert_has(sh_cs, "Key  Context            Action")
    H.assert_has(sh_cs, "Right Arrow (or f / j)  Follow active link")
    H.assert_has(sh_cs, "Tab  Anywhere           Select next link")

    local al_html = '<p align="left">Left text</p><p align="center">Centered text</p><p align="right">Right text</p>\n'
    local sh_al = H.assert_ok(H.tam({ "show", "-", "--pipe" }, { stdin = al_html })).stdout
    H.assert_re(sh_al, "^Left text$", "p align=left failed", re.M)
    H.assert_re(sh_al, "^                                 Centered text$", "p align=center failed", re.M)
    H.assert_re(sh_al, "^                                                                      Right text$", "p align=right failed", re.M)

    local br = H.tam({ "browse" }, { merge_stderr = true })
    H.assert_fail(br, "tam browse unexpectedly succeeded")
    H.assert_has(br.stdout, "unrecognized argument 'browse'")
    H.pass("show subcommand and retired browse subcommand")
end
