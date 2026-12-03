#!/usr/bin/env luajit
-- build_bud.lua: Build the rootstock-agnostic tam-bud payload: /usr/bin/tam + /usr/share/doc/tamlinux/.
local src_dir = arg[0]:match("^(.*)/[^/]+$") or "."
local root_guess = src_dir .. "/.."
package.path = root_guess .. "/tools/lib/?.lua;" .. package.path

local posix = require("posix")
local proc = require("proc")
local cli = require("cli")

local ROOT = posix.realpath(root_guess) or posix.abspath(root_guess)

local BUILD_ENV = {
    PATH = "/usr/bin:/bin",
    LC_ALL = "C.UTF-8",
    PKG_CONFIG_LIBDIR = "/usr/lib/pkgconfig:/usr/share/pkgconfig",
    GIT_NO_LAZY_FETCH = "1",
}

local function read_pins(lock_path)
    local text = assert(posix.read_file(lock_path), "cannot read " .. lock_path)
    local pins = {}
    for line in text:gmatch("[^\n]+") do
        line = line:match("^%s*(.-)%s*$")
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local name, rev = line:match("^(%S+)%s+(%S+)$")
            if not name or not rev or not rev:match("^[0-9a-f]+$") or #rev ~= 40 then
                error("invalid commit pin: " .. line)
            end
            pins[name] = rev
        end
    end
    if not pins.libtam then
        error("missing libtam pin in " .. lock_path)
    end
    return pins
end

local function snapshot_git(repo, revision, target, env)
    assert(posix.makedirs(target))
    local res = proc.run({ "/usr/bin/git", "-C", repo, "archive", revision }, {
        env = env,
        capture = true,
        check = true,
    })
    proc.run({ "/usr/bin/tar", "-xf", "-", "-C", target }, {
        env = env,
        stdin = res.stdout,
        capture = true,
        check = true,
    })
end

local function main()
    local opts = cli.parse(arg, {
        options = { repos = true, out = true },
    })
    if not opts.repos or not opts.out then
        io.stderr:write("Usage: build_bud.lua --repos DIR --out DIR\n")
        os.exit(1)
    end
    local repos = posix.realpath(opts.repos) or posix.abspath(opts.repos)
    local out = posix.abspath(opts.out)
    local pins = read_pins(posix.join(ROOT, "components.lock"))
    local jobs = "-j" .. tostring(posix.cpu_count())

    if posix.exists(out) then posix.rmtree(out) end
    assert(posix.makedirs(out))

    local tmp = assert(posix.mkdtemp("tam-bud-"))
    local ok, err = pcall(function()
        local env = {}
        for k, v in pairs(BUILD_ENV) do env[k] = v end
        env.HOME = tmp
        env.GIT_CEILING_DIRECTORIES = tmp

        -- 1. Stage the static libtam archives in a temporary prefix.
        local libtam_src = posix.join(tmp, "libtam-src")
        local libtam_prefix = posix.join(tmp, "libtam-prefix")
        snapshot_git(posix.join(repos, "libtam"), pins.libtam, libtam_src, BUILD_ENV)
        proc.run({ "/usr/bin/make", "-C", libtam_src, jobs, "install", "PREFIX=" .. libtam_prefix }, {
            env = env,
            check = true,
        })

        -- 2. Link the tam command against those archives.
        local tam_build = posix.join(tmp, "tam-build")
        proc.run({
            "/usr/bin/make", "-C", ROOT, jobs, "command",
            "BUILD=" .. tam_build,
            "LIBTAM_PREFIX=" .. libtam_prefix,
            "CULTIVAR_ROOT=/usr/lib/tamlinux/current",
            "DATADIR=/usr/lib/tamlinux/current/share/tamlinux/knowledge",
            "DOCDIR=/usr/share/doc",
        }, { env = env, check = true })

        local command = posix.join(out, "usr/bin/tam")
        assert(posix.makedirs(posix.dirname(command)))
        assert(posix.copy_file(posix.join(tam_build, "tam"), command, true))

        proc.run({
            "/usr/bin/luajit", posix.join(ROOT, "tools/assemble-corpus.lua"),
            "--output", posix.join(out, "usr/share/doc/tamlinux"),
        }, { env = env, check = true })
    end)
    posix.rmtree(tmp)
    if not ok then
        io.stderr:write("build_bud: " .. tostring(err) .. "\n")
        os.exit(1)
    end
    io.stdout:write(string.format("Built tam-bud in %s (/usr/bin/tam + /usr/share/doc/tamlinux/)\n", out))
end

main()
