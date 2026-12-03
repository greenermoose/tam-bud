local T = require("tam_test")
local P = require("tam_test.process")
package.path = "tools/lib/?.lua;" .. package.path
local json = require("json")
local S = T.suite("Grow cultivar")

local function probe(...)
    local r = P.run({ "python3", "-B", "tests/grow/cultivar_probe.py", ... }, { env = { PYTHONPATH = "grow" } })
    T.eq(r.code, 0, r.stderr)
    return json.decode(r.stdout)
end

local function repository(fn)
    T.with_tempdir(function(root)
        local repo = root .. "/tamlinux"
        T.eq(P.run({ "mkdir", repo }).code, 0)
        local env = { PATH = "/usr/bin:/bin", GIT_AUTHOR_NAME = "Test", GIT_AUTHOR_EMAIL = "test@example.invalid",
            GIT_COMMITTER_NAME = "Test", GIT_COMMITTER_EMAIL = "test@example.invalid" }
        local function git(...)
            local r = P.run({ "/usr/bin/git", "-C", repo, ... }, { env = env, clear_env = true })
            T.eq(r.code, 0, r.stderr)
            return (r.stdout:gsub("\n+$", ""))
        end
        local function revision(version, cultivar)
            P.write(repo .. "/VERSION", version .. "\n")
            P.write(repo .. "/CULTIVAR", cultivar .. "\n")
            git("add", "VERSION", "CULTIVAR")
            git("commit", "-q", "-m", version)
            return git("rev-parse", "HEAD")
        end
        git("init", "-q")
        local first = revision("0.6.42", "KBN WB")
        git("tag", "0.6.42")
        local head = revision("0.7.10", "Northern Torch")
        fn(repo, first, head, root)
    end)
end

S.test("default resolves to HEAD", function()
    repository(function(repo, _, head) T.eq(probe("resolve", repo).revision, head) end)
end)
S.test("exact version tag", function()
    repository(function(repo, first) T.eq(probe("resolve", repo, "0.6.42").revision, first) end)
end)
S.test("minor version prefix", function()
    repository(function(repo, first) T.eq(probe("resolve", repo, "0.6").revision, first) end)
end)
S.test("case-insensitive cultivar names", function()
    repository(function(repo, first, head)
        T.eq(probe("resolve", repo, "kbn wb").revision, first)
        T.eq(probe("resolve", repo, "Northern Torch").revision, head)
    end)
end)
S.test("unknown cultivar reports an error", function()
    repository(function(repo)
        T.contains(probe("resolve", repo, "NoSuchCultivar").error, "unknown cultivar")
    end)
end)
S.test("bare grow dispatches with the cultivar", function()
    T.with_tempdir(function(root)
        local result = probe("dispatch", root, "Northern Torch")
        T.eq(result.calls, 1)
        T.eq(result.cultivar, "Northern Torch")
    end)
end)

return S
