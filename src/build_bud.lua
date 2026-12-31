#!/usr/bin/env lua5.5
-- build_bud.lua: Build the rootstock-agnostic tam-bud payload: /usr/bin/tam + /usr/share/doc/tamlinux/.
local src_dir = arg[0]:match("^(.*)/[^/]+$") or "."
local root_guess = src_dir .. "/.."
package.path = root_guess .. "/tools/lib/?.lua;" .. root_guess .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local proc = require("tam.proc")
local cli = require("tam.cli")
local json = require("tam.json")

local ROOT = posix.realpath(root_guess) or posix.abspath(root_guess)

local BUILD_ENV = {
    PATH = "/usr/bin:/bin",
    LC_ALL = "C.UTF-8",
    PKG_CONFIG_LIBDIR = "/usr/lib64/pkgconfig:/usr/lib/pkgconfig:/usr/share/pkgconfig",
    GIT_NO_LAZY_FETCH = "1",
}

local function read_manifest()
    local path = posix.join(ROOT, "source-build.json")
    local manifest = json.decode(assert(posix.read_file(path), "cannot read " .. path))
    local revision = manifest.libtam_revision
    if type(revision) ~= "string" or #revision ~= 40 or not revision:match("^[0-9a-f]+$") then
        error("source-build.json: invalid libtam_revision")
    end
    return manifest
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
    local manifest = read_manifest()
    local jobs = "-j" .. tostring(posix.cpu_count())

    local tmp = assert(posix.mkdtemp("tam-bud-"))
    local ok, err = pcall(function()
        local env = {}
        for k, v in pairs(BUILD_ENV) do env[k] = v end
        env.HOME = tmp
        env.GIT_CEILING_DIRECTORIES = tmp
        local cpath = os.getenv("LUA_CPATH_5_5")
        if cpath and cpath ~= "" then env.LUA_CPATH_5_5 = cpath end

        -- 1. Stage the static libtam archives in a temporary prefix.
        local libtam_repo = posix.join(repos, "libtam")
        if not posix.is_dir(posix.join(libtam_repo, ".git")) then
            error(string.format(
                "libtam checkout not found at %s (needed for pinned revision %s from source-build.json).\n"
                .. "  Obtain libtam next to tam-bud from:\n"
                .. "    Internet:   git clone https://github.com/greenermoose/libtam.git %s\n"
                .. "    Local link: git clone git://127.0.0.1:9418/libtam %s\n"
                .. "    Media:      git clone <media>/repos/libtam.bundle %s",
                libtam_repo, manifest.libtam_revision:sub(1, 12),
                libtam_repo, libtam_repo, libtam_repo
            ), 0)
        end
        local libtam_src = posix.join(tmp, "libtam-src")
        local libtam_prefix = posix.join(tmp, "libtam-prefix")
        snapshot_git(libtam_repo, manifest.libtam_revision, libtam_src, BUILD_ENV)
        local version = assert(posix.read_file(posix.join(libtam_src, "VERSION")))
        if version:match("^%s*(.-)%s*$") ~= manifest.libtam_version then
            error("libtam source version does not match source-build.json")
        end
        proc.run({ "/usr/bin/make", "-C", libtam_src, jobs, "install", "LUA=/usr/bin/lua5.5", "PREFIX=" .. libtam_prefix }, {
            env = env,
            check = true,
        })

        -- 2. Link the tam command against those archives.
        local tam_build = posix.join(tmp, "tam-build")
        proc.run({
            "/usr/bin/make", "-C", ROOT, jobs, "command",
            "BUILD=" .. tam_build, "LUA=/usr/bin/lua5.5",
            "LIBTAM_PREFIX=" .. libtam_prefix,
            "CULTIVAR_ROOT=/usr/lib/tamlinux/current",
            "DATADIR=/usr/lib/tamlinux/current/share/tamlinux/knowledge",
            "DOCDIR=/usr/share/doc",
        }, { env = env, check = true })

        if posix.exists(out) then posix.rmtree(out) end
        local command = posix.join(out, "usr/bin/tam")
        assert(posix.makedirs(posix.dirname(command)))
        assert(posix.copy_file(posix.join(tam_build, "tam"), command, true))
        assert(posix.copy_file(posix.join(tam_build, "tam-go"), posix.join(out, "usr/bin/tam-go"), true))
        assert(posix.copy_file(posix.join(tam_build, "tam-grow"), posix.join(out, "usr/bin/tam-grow"), true))
        assert(posix.copy_file(posix.join(tam_build, "tam-wipe"), posix.join(out, "usr/bin/tam-wipe"), true))

        proc.run({
            "/usr/bin/lua5.5", posix.join(ROOT, "tools/assemble-corpus.lua"),
            "--output", posix.join(out, "usr/share/doc/tamlinux"),
        }, { env = env, check = true })

        -- 3. Stage libtam's Lua modules inside the bootstrap build tree so
        -- Grow runs from the checkout even on a bare rootstock with no installed libtam.
        local lua_src = posix.join(libtam_src, "lua/tam")
        if posix.is_dir(lua_src) then
            local lua_dst = posix.join(out, "lib/lua/tam")
            assert(posix.makedirs(lua_dst))
            for _, name in ipairs(assert(posix.listdir(lua_src))) do
                if name:match("%.lua$") then
                    assert(posix.copy_file(posix.join(lua_src, name), posix.join(lua_dst, name), true))
                end
            end
        end
    end)
    posix.rmtree(tmp)
    if not ok then
        io.stderr:write("build_bud: " .. tostring(err) .. "\n")
        os.exit(1)
    end
    io.stdout:write(string.format("Built tam-bud in %s (/usr/bin/{tam,tam-go,tam-grow,tam-wipe} + /usr/share/doc/tamlinux/)\n", out))
end

main()
