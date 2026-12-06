-- Behavioral tests for the Makefile's check-clean-tree install guard.
local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/../tools/lib/?.lua;" .. package.path

local posix = require("posix")
local proc = require("proc")
local T = require("test")

local REPO = assert(posix.realpath(script_dir .. "/.."))
local MAKEFILE = REPO .. "/Makefile"

local S = T.suite("test_install_guard")

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function git(root, ...)
    local argv = { "git", "-C", root, ... }
    proc.run(argv, { capture = true, check = true })
end

local function with_repo(fn)
    T.with_tempdir(function(tmp)
        local root = tmp .. "/tam"
        assert(posix.makedirs(root .. "/knowledge"))
        assert(posix.makedirs(root .. "/src"))
        assert(posix.copy_file(MAKEFILE, root .. "/Makefile"))
        assert(posix.write_file(root .. "/src/tam.c", "int main(void) { return 0; }\n"))
        assert(posix.write_file(root .. "/knowledge/page.html", "<h1>Page</h1>\n"))
        assert(posix.write_file(root .. "/knowledge/index.tsv", "topic\tpath\n"))
        git(root, "init", "-q")
        git(root, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "add", ".")
        git(root, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "init")

        local function guard(target_root, ...)
            local argv = { "make", "--no-print-directory", "-C", target_root or root, "check-clean-tree", ... }
            return proc.run(argv, { capture = true })
        end

        fn(tmp, root, guard)
    end)
end

S.test("test_clean_tree_passes", function()
    with_repo(function(_, _, guard)
        T.eq(guard().code, 0)
    end)
end)

S.test("test_page_edit_is_refused", function()
    with_repo(function(_, root, guard)
        assert(posix.write_file(root .. "/knowledge/page.html", "<h1>Edited</h1>\n"))
        local res = guard()
        T.neq(res.code, 0)
        T.contains(res.stderr, "refusing to install from a dirty tree")
        T.contains(res.stderr, "knowledge/page.html")
        T.contains(res.stderr, "Commit or discard")
    end)
end)

S.test("test_untracked_command_source_is_refused", function()
    with_repo(function(_, root, guard)
        assert(posix.write_file(root .. "/src/new.c", "\n"))
        local res = guard()
        T.neq(res.code, 0)
        T.contains(res.stderr, "src/new.c")
    end)
end)

S.test("test_stale_index_names_the_follow_up_commit", function()
    with_repo(function(_, root, guard)
        assert(posix.write_file(root .. "/knowledge/index.tsv", "topic\tpath\trev\n"))
        local res = guard()
        T.neq(res.code, 0)
        T.contains(res.stderr, "Only the regenerated corpus index changed")
        T.contains(res.stderr, "Refresh corpus index revisions after")
    end)
end)

S.test("test_coverage_report_is_a_generated_index_output", function()
    with_repo(function(_, root, guard)
        assert(posix.write_file(root .. "/knowledge/coverage.json", "{}\n"))
        local res = guard()
        T.neq(res.code, 0)
        T.contains(res.stderr, "Only the regenerated corpus index changed")
        T.contains(res.stderr, "knowledge/coverage.json")
    end)
end)

S.test("test_component_coverage_report_is_a_generated_index_output", function()
    with_repo(function(_, root, guard)
        assert(posix.write_file(root .. "/knowledge/component-coverage.json", "{}\n"))
        local res = guard()
        T.neq(res.code, 0)
        T.contains(res.stderr, "Only the regenerated corpus index changed")
        T.contains(res.stderr, "knowledge/component-coverage.json")
    end)
end)

S.test("test_paths_outside_the_install_are_ignored", function()
    with_repo(function(_, root, guard)
        assert(posix.write_file(root .. "/notes.md", "scratch\n"))
        T.eq(guard().code, 0)
    end)
end)

S.test("test_staged_install_is_not_checked", function()
    with_repo(function(_, root, guard)
        assert(posix.write_file(root .. "/knowledge/page.html", "<h1>Edited</h1>\n"))
        T.eq(guard(root, "DESTDIR=/stage").code, 0)
    end)
end)

S.test("test_source_without_git_is_not_checked", function()
    with_repo(function(tmp, root, guard)
        local plain = tmp .. "/plain"
        assert(posix.copytree(root, plain, function(name) return name == ".git" end))
        T.eq(guard(plain).code, 0)
    end)
end)

S.test("test_default_prefix_with_nix", function()
    with_repo(function(tmp, root)
        local home = tmp .. "/home"
        local res = proc.run(
            { "make", "--no-print-directory", "-C", root, "-f", "Makefile", "-f", "-", "print-prefix" },
            {
                stdin = "print-prefix: ; @echo $(PREFIX)\n",
                capture = true,
                check = true,
                env = { HOME = home, NIX_PROFILES = "/nix/var/nix/profiles/default" },
            }
        )
        T.eq(trim(res.stdout), home .. "/.local")
    end)
end)

S.test("test_default_prefix_without_nix", function()
    with_repo(function(tmp, root)
        local home = tmp .. "/home"
        local res = proc.run(
            { "make", "--no-print-directory", "-C", root, "-f", "Makefile", "-f", "-", "print-prefix" },
            {
                stdin = "print-prefix: ; @echo $(PREFIX)\n",
                capture = true,
                check = true,
                env = { HOME = home, PATH = "/bin:/usr/bin" },
            }
        )
        T.eq(trim(res.stdout), home .. "/.local")
    end)
end)

S.test("test_explicit_prefix_override", function()
    with_repo(function(_, root)
        local res = proc.run(
            { "make", "--no-print-directory", "-C", root, "PREFIX=/custom/opt",
              "-f", "Makefile", "-f", "-", "print-prefix" },
            {
                stdin = "print-prefix: ; @echo $(PREFIX)\n",
                capture = true,
                check = true,
            }
        )
        T.eq(trim(res.stdout), "/custom/opt")
    end)
end)

S.test("test_staged_essential_install_contains_its_own_index", function()
    with_repo(function(tmp)
        local staged_dest = tmp .. "/staged"
        proc.run(
            { "make", "--no-print-directory", "-C", REPO,
              "install-corpus", "PREFIX=/usr", "DESTDIR=" .. staged_dest },
            { capture = true, check = true }
        )
        local guide = staged_dest .. "/usr/share/doc/tamlinux/knowledge"
        T.ok(posix.is_file(guide .. "/index.tsv"))
        T.ok(posix.is_file(guide .. "/paths/first-steps.html"))
        T.is_false(posix.exists(guide .. "/tldr"))
    end)
end)

if arg and arg[0] and arg[0]:match("test_install_guard%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
