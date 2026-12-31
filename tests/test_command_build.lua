-- Compile small fixtures to verify actual incremental Make behavior.
local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/../tools/lib/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local proc = require("tam.proc")
local T = require("test")

local REPO = assert(posix.realpath(script_dir .. "/.."))

local S = T.suite("test_command_build")

local function has_cc()
    local res = proc.run({ "sh", "-c", "command -v cc >/dev/null 2>&1" }, { capture = true })
    return res.code == 0
end

local function count_substr(s, needle)
    local count = 0
    local pos = 1
    while true do
        local i = s:find(needle, pos, true)
        if not i then break end
        count = count + 1
        pos = i + #needle
    end
    return count
end

local function with_fixture(fn)
    if not has_cc() then
        T.skip("C compiler is unavailable")
    end
    T.with_tempdir(function(root)
        assert(posix.copy_file(REPO .. "/Makefile", root .. "/Makefile"))
        assert(posix.makedirs(root .. "/src"))
        assert(posix.write_file(root .. "/src/tam.c", "int helper(void); int main(void) { return helper(); }\n"))
        assert(posix.write_file(root .. "/src/upgrade.c", "int unused(void) { return 0; }\n"))
        assert(posix.write_file(root .. "/src/other.c", '#include "used.h"\nint helper(void) { return VALUE; }\n'))
        assert(posix.write_file(root .. "/src/used.h", "#define VALUE 0\n"))
        assert(posix.write_file(root .. "/src/unused.h", "#define UNUSED 1\n"))

        local base_args = {
            "make", "--no-print-directory", "command",
            "SRC=src/tam.c src/upgrade.c src/other.c",
            "LIBTAM_CFLAGS=", "LIBTAM_LIBS=", "LIBTAM_ARCHIVE=",
            "LIBTAM_RENDER_LIBS=", "LIBTAM_RENDER_ARCHIVE=",
            "TERMINFO_CFLAGS=", "TERMINFO_LIBS=",
            "LDLIBS=",
        }

        local function build(...)
            local argv = {}
            for i = 1, #base_args do argv[i] = base_args[i] end
            local extra = { ... }
            for i = 1, #extra do argv[#argv + 1] = extra[i] end
            local env = posix.environ()
            env.MAKEFLAGS = ""
            env.MFLAGS = ""
            local res = proc.run(argv, {
                cwd = root,
                env = env,
                capture = true,
                timeout = 20,
            })
            T.eq(res.code, 0, res.stdout .. res.stderr)
            return res.stdout
        end

        fn(root, build)
    end)
end

S.test("test_only_real_dependants_recompile_and_link_flags_only_relink", function()
    with_fixture(function(root, build)
        build()
        T.eq(build(), "")
        assert(posix.write_file(root .. "/src/unused.h", "#define UNUSED 2\n"))
        T.eq(build(), "")
        assert(posix.write_file(root .. "/src/used.h", "#define VALUE 1\n"))
        local out = build()
        T.contains(out, "-c src/other.c")
        T.not_contains(out, "-c src/tam.c")
        T.not_contains(out, "-c src/upgrade.c")
        out = build("LDFLAGS=-Wl,--as-needed")
        T.not_contains(out, " -c ")
        T.contains(out, " -o build/tam")
        out = build("CFLAGS=-O0")
        T.eq(count_substr(out, " -c "), 3)
    end)
end)

S.test("test_identity_changes_touch_only_identity_consumers", function()
    with_fixture(function(_, build)
        build("TAM_BUILD_ID=before", "TAM_SOURCE_REVISION=before")
        local out = build("TAM_BUILD_ID=after", "TAM_SOURCE_REVISION=after")
        T.contains(out, "-c src/tam.c")
        T.contains(out, "-c src/upgrade.c")
        T.not_contains(out, "-c src/other.c")
        T.eq(build("TAM_BUILD_ID=after", "TAM_SOURCE_REVISION=after"), "")
    end)
end)

-- The Makefile sets CPPFLAGS with `override`, so the corpus and doc paths
-- must use `override` too; a plain `+=` is silently dropped and the command
-- then reads a packaged corpus instead of the prefix it was installed under.
S.test("test_compiled_paths_reach_the_compiler", function()
    with_fixture(function(_, build)
        local out = build()
        T.contains(out, "-DTAM_DATADIR=")
        T.contains(out, "-DTAM_DOCDIR=")
        T.contains(out, "-DTAM_CULTIVAR_ROOT=")
    end)
end)

S.test("test_static_archive_changes_relink", function()
    with_fixture(function(root, build)
        local archive = root .. "/libtam.a"
        assert(posix.write_file(archive, "!<arch>\n"))
        local arg_opt = "LIBTAM_ARCHIVE=" .. archive
        build(arg_opt)
        T.eq(build(arg_opt), "")
        assert(posix.write_file(archive, "!<arch>\n"))
        local out = build(arg_opt)
        T.not_contains(out, " -c ")
        T.contains(out, " -o build/tam")
    end)
end)

S.test("test_help_src_excludes_non_help_sources", function()
    local res = proc.run(
        { "make", "--no-print-directory", "-C", REPO, "-f", "Makefile", "-f", "-", "print-help-src" },
        {
            stdin = "print-help-src: ; @echo $(HELP_SRC)\n",
            capture = true,
            check = true,
            timeout = 20,
        }
    )
    local srcs = {}
    for tok in res.stdout:gmatch("%S+") do
        srcs[tok] = true
    end
    T.ok(srcs["src/tam.c"], "HELP_SRC must include src/tam.c")
    T.ok(srcs["src/doc_avail.c"], "HELP_SRC must include src/doc_avail.c")
    local forbidden = {
        "src/wipe.c", "src/wipe_main.c",
        "src/install.c", "src/look_hw.c", "src/upgrade.c", "src/grow_main.c", "src/where.c",
        "src/start_cmd.c", "src/run_cmd.c", "src/go_main.c",
    }
    for _, path in ipairs(forbidden) do
        T.is_false(srcs[path] == true, "HELP_SRC must not contain " .. path)
    end
    for tok in pairs(srcs) do
        T.is_false(tok:match("^src/start/") ~= nil, "HELP_SRC must not contain " .. tok)
    end
end)

if arg and arg[0] and arg[0]:match("test_command_build%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
