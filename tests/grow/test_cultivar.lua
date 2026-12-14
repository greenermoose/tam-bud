local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local build = require("tam_grow.build")
local main = require("tam_grow.main")
local preflight = require("tam_grow.preflight")
local S = T.suite("Grow cultivar")

local function resolve(repo, cultivar)
    local ok, result = pcall(build.resolve_cultivar_ref, repo, cultivar)
    if ok then return { revision = result } end
    return { error = tostring(result) }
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
        local second = revision("0.7.27", "Northern Torch")
        git("tag", "0.7.27")
        local head = revision("0.8.0", "Bear Swamp")
        fn(repo, first, head, root, second)
    end)
end

S.test("default resolves to HEAD", function()
    repository(function(repo, _, head) T.eq(resolve(repo).revision, head) end)
end)
S.test("exact version tag", function()
    repository(function(repo, first, _, _, second)
        T.eq(resolve(repo, "0.6.42").revision, first)
        T.eq(resolve(repo, "0.7.27").revision, second)
    end)
end)
S.test("minor version prefix", function()
    repository(function(repo, first, head, _, second)
        T.eq(resolve(repo, "0.6").revision, first)
        T.eq(resolve(repo, "0.7").revision, second)
        T.eq(resolve(repo, "0.8").revision, head)
    end)
end)
S.test("case-insensitive cultivar names", function()
    repository(function(repo, first, head, _, second)
        T.eq(resolve(repo, "kbn wb").revision, first)
        T.eq(resolve(repo, "Northern Torch").revision, second)
        T.eq(resolve(repo, "bear swamp").revision, head)
    end)
end)
S.test("unknown cultivar reports an error", function()
    repository(function(repo)
        T.contains(resolve(repo, "NoSuchCultivar").error, "unknown cultivar")
    end)
end)
S.test("the pinned tam-pane version selects the compositor dependencies", function()
    T.with_tempdir(function(root)
        local pane = root .. "/tam-pane"
        T.eq(P.run({ "git", "init", "-q", pane }).code, 0)
        local function revision(version)
            P.write(pane .. "/VERSION", version .. "\n")
            T.eq(P.run({ "git", "-C", pane, "add", "VERSION" }).code, 0)
            local result = P.run({ "git", "-C", pane, "-c", "user.name=Test",
                "-c", "user.email=test@example.invalid", "commit", "-qm", version })
            T.eq(result.code, 0, result.stderr)
            return { ["tam-pane"] = P.run({ "git", "-C", pane, "rev-parse", "HEAD" }).stdout:match("%x+") }
        end
        local old, last = revision("0.7.59"), revision("0.8.28")
        local native, later = revision("0.8.29"), revision("0.10.0")
        local invalid = revision("broken")
        P.write(pane .. "/VERSION", "0.1.0\n")
        T.eq(build.needs_wlroots(root, old), true)
        T.eq(build.needs_wlroots(root, last), true)
        T.eq(build.needs_wlroots(root, native), false)
        T.eq(build.needs_wlroots(root, later), false)
        T.eq(pcall(build.needs_wlroots, root, invalid), false)
        T.eq(pcall(build.needs_wlroots, root, { ["tam-pane"] = ("a"):rep(40) }), false)
    end)
end)
S.test("bare grow dispatches with the cultivar", function()
    T.with_tempdir(function(root)
        local orig_build = build.build
        local orig_bp = preflight.build_problems
        local orig_rp = preflight.runtime_problems
        local calls, seen_cultivar = 0, nil
        preflight.build_problems = function() return {} end
        preflight.runtime_problems = function() return {} end
        build.build = function(_, _, _, _, _, selected)
            calls = calls + 1
            seen_cultivar = selected
            error("DISPATCH_OBSERVED", 0)
        end
        local ok, err = pcall(main.run,
            { "--cultivar", "Northern Torch", "--root", root, "--repos", root, "--work", root .. "/work" },
            "grow", "grow/main.lua")
        build.build = orig_build
        preflight.build_problems = orig_bp
        preflight.runtime_problems = orig_rp
        T.eq(ok, false)
        T.eq(tostring(err), "DISPATCH_OBSERVED")
        T.eq(calls, 1)
        T.eq(seen_cultivar, "Northern Torch")
    end)
end)

return S
