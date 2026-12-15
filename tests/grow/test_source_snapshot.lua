local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local snapshot = require("tam_grow.source_snapshot")
local S = T.suite("Grow source snapshot")

local environment = {
    PATH = "/usr/bin:/bin", LC_ALL = "C.UTF-8", GIT_NO_LAZY_FETCH = "1",
    GIT_AUTHOR_NAME = "Test", GIT_AUTHOR_EMAIL = "test@example.invalid",
    GIT_COMMITTER_NAME = "Test", GIT_COMMITTER_EMAIL = "test@example.invalid",
}

local function run(argv)
    local result = P.run(argv, { env = environment, clear_env = true })
    T.eq(result.code, 0, result.stderr)
    return result.stdout
end

local function fixture(fn)
    T.with_tempdir(function(root)
        local repo = root .. "/source"
        run({ "git", "init", "-q", repo })
        local function git(...)
            return run({ "git", "-C", repo, ... })
        end
        local path = repo .. "/program"
        P.write(path, "pinned\n")
        run({ "chmod", "755", path })
        run({ "ln", "-s", "program", repo .. "/link" })
        git("add", "program", "link")
        git("commit", "-qm", "source")
        fn(root, repo, git)
    end)
end

S.test("extracts pinned bytes, modes and links from Git", function()
    fixture(function(root, repo, git)
        local revision = git("rev-parse", "HEAD"):match("^%x+")
        P.write(repo .. "/program", "working tree\n")
        local target = root .. "/snapshot"
        snapshot.snapshot(repo, revision, target, environment)
        T.eq(P.read(target .. "/program"), "pinned\n")
        T.eq(run({ "stat", "-c", "%a", target .. "/program" }), "755\n")
        T.eq(run({ "readlink", target .. "/link" }), "program\n")
    end)
end)

S.test("leaves the source clone's index and status untouched", function()
    fixture(function(root, repo, git)
        local pinned = git("rev-parse", "HEAD"):match("^%x+")
        P.write(repo .. "/program", "newer\n")
        P.write(repo .. "/added", "only in HEAD\n")
        git("add", "program", "added")
        git("commit", "-qm", "newer")
        P.write(repo .. "/staged", "staged work\n")
        git("add", "staged")
        local status = git("status", "--porcelain")
        local index = P.read(repo .. "/.git/index")
        local target = root .. "/snapshot"
        snapshot.snapshot(repo, pinned, target, environment)
        T.eq(P.read(target .. "/program"), "pinned\n")
        T.eq(P.run({ "test", "-e", target .. "/added" }).code, 1)
        T.eq(P.run({ "test", "-e", target .. "/staged" }).code, 1)
        T.eq(git("status", "--porcelain"), status)
        T.eq(P.read(repo .. "/.git/index"), index)
        T.eq(#assert(io.popen("ls -A " .. root)):read("*a"):gsub("[^\n]", ""), 2)
    end)
end)

S.test("rejects relative archive links outside the extracted tree", function()
    fixture(function(root, repo, git)
        run({ "ln", "-s", "../outside", repo .. "/outside" })
        git("add", "outside")
        git("commit", "-qm", "unsafe link")
        local target = root .. "/snapshot"
        local ok, detail = pcall(snapshot.snapshot, repo, "HEAD", target, environment)
        T.eq(ok, false)
        T.contains(detail, "Archive link leaves the source tree")
        T.eq(P.run({ "test", "-e", target }).code, 1)
    end)
end)

return S
