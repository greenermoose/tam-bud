local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local build = require("tam_grow.build")
local S = T.suite("Grow build cache")

local function run(argv, opts)
    local result = P.run(argv, opts)
    T.eq(result.code, 0, result.stderr)
    return result.stdout
end

local function cache_entry(root, name, key, payload)
    local calls = {}
    local path, hit = build.ensure_cached(root, name, key, function(tmp_dir)
        calls[#calls + 1] = payload
        local out = tmp_dir .. "/dest"
        local subject = out .. "/usr/bin/demo"
        run({ "mkdir", "-p", out .. "/usr/bin" })
        P.write(subject, payload)
        run({ "chmod", "755", subject })
        return out
    end)
    return { path = path, hit = hit, calls = calls }
end

local function clone_tree(source, target)
    local ok, err = pcall(build.clone_tree, source, target)
    if ok then return {} end
    return { error = tostring(err) }
end

S.test("cache hits skip the builder and prune stale entries", function()
    T.with_tempdir(function(dir)
        local root = dir .. "/cache"
        local function cache(...) return cache_entry(root, ...) end
        local first = cache("tam", "key1", "v1")
        T.eq(first.hit, false)
        T.eq(first.calls, { "v1" })
        local again = cache("tam", "key1", "v1-rebuilt")
        T.eq(again.hit, true)
        T.eq(again.path, first.path)
        T.eq(again.calls, {})
        T.eq(P.read(again.path .. "/usr/bin/demo"), "v1")
        P.sleep(0.01)
        local second = cache("tam", "key2", "v2")
        T.eq(second.hit, false)
        P.sleep(0.01)
        local third = cache("tam", "key3", "v3")
        T.eq(third.hit, false)
        T.eq(P.run({ "test", "-e", first.path }).code, 1)
        run({ "test", "-d", second.path })
        run({ "test", "-d", third.path })
        local edit = cache("tam-edit", "ekey", "edit")
        local grid = cache("tam-grid", "dkey", "data")
        T.eq(edit.hit, false)
        T.eq(grid.hit, false)
        T.eq(cache("tam", "key3", "v3").hit, true)
        run({ "test", "-d", edit.path })
        run({ "test", "-d", grid.path })
    end)
end)

S.test("files reach the disk before a cache entry gets its name", function()
    local files = require("tam_grow.files")
    T.with_tempdir(function(dir)
        local real, seen = files.sync_filesystem, {}
        files.sync_filesystem = function(path)
            seen[#seen + 1] = path
            T.eq(P.run({ "test", "-e", dir .. "/cache/tam/key" }).code, 1)
            real(path)
        end
        local ok, reason = pcall(function()
            cache_entry(dir .. "/cache", "tam", "key", "v1")
            T.eq(cache_entry(dir .. "/cache", "tam", "key", "v1").hit, true)
        end)
        files.sync_filesystem = real
        T.ok(ok, tostring(reason))
        T.eq(seen, { dir .. "/cache/tam" })
    end)
end)

S.test("tree clones merge and reject collisions", function()
    T.with_tempdir(function(dir)
        local first, second, stage = dir .. "/c1", dir .. "/c2", dir .. "/stage"
        run({ "mkdir", "-p", first .. "/usr/bin", second .. "/usr/bin", stage })
        P.write(first .. "/usr/bin/a", "alpha")
        P.write(second .. "/usr/bin/b", "beta")
        run({ "chmod", "755", first .. "/usr/bin/a" })
        T.eq(clone_tree(first, stage).error, nil)
        T.eq(clone_tree(second, stage).error, nil)
        T.eq(P.read(stage .. "/usr/bin/a"), "alpha")
        T.eq(P.read(stage .. "/usr/bin/b"), "beta")
        T.eq(run({ "stat", "-c", "%a", stage .. "/usr/bin/a" }), "755\n")
        T.contains(clone_tree(first, stage).error, "collision")
    end)
end)

S.test("cache_dir separates non-Arch rootstocks and resolve_jobs bounds parallelism", function()
    T.eq(build.cache_dir("/work", nil), "/work/cache")
    T.eq(build.cache_dir("/work", "arch-systemd"), "/work/cache")
    T.eq(build.cache_dir("/work", "alpine-openrc"), "/work/cache/alpine-openrc")
    T.eq(build.cache_dir("/work", "void-runit"), "/work/cache/void-runit")
    T.eq(build.cache_dir("/work", "gentoo-openrc"), "/work/cache/gentoo-openrc")

    T.eq(build.resolve_jobs("2", 8, 16384), 2)
    T.eq(build.resolve_jobs(4, 2, 2048), 4)
    T.eq(build.resolve_jobs(nil, 8, 16384), 8)
    T.eq(build.resolve_jobs(nil, 8, 2048), 2)
    T.eq(build.resolve_jobs(nil, 1, 1024), 1)
    for _, bad in ipairs({ "0", "-2", "abc", "1.5", "" }) do
        local ok, err = pcall(build.resolve_jobs, bad, 4, 8192)
        T.eq(ok, false, "expected invalid --jobs: " .. bad)
        T.contains(tostring(err), "invalid --jobs value")
    end
end)

S.test("keyboard consumers wait for both staged archives", function()
    T.with_tempdir(function(dir)
        run({ "mkdir", dir .. "/lib" })
        for _, name in ipairs({ "libtam-actions.a", "libtam-keymap.a" }) do
            local ok, err = pcall(build.check_keyboard_archives, dir)
            T.eq(ok, false)
            T.contains(tostring(err), "stage " .. name .. " from libtam before building keyboard programs")
            P.write(dir .. "/lib/" .. name, "!<arch>\n")
        end
        build.check_keyboard_archives(dir)
    end)
end)

S.test("both packaged keyboard programs must be independent of libxkbcommon", function()
    T.with_tempdir(function(dir)
        local src, lib = dir .. "/main.c", dir .. "/mock.so"
        P.write(src, "int main(void) { return 0; }\n")
        run({ "cc", "-shared", "-fPIC", "-Wl,-soname,libxkbcommon.so.0", src, "-o", lib })
        local macro, input = dir .. "/tam-macro", dir .. "/tam-input"
        run({ "cc", src, "-o", macro })
        run({ "cp", macro, input })
        build.check_keyboard_programs(dir)
        for _, name in ipairs({ "tam-input", "tam-macro" }) do
            run({ "cc", src, "-Wl,--no-as-needed", lib, "-o", dir .. "/" .. name })
            local ok, err = pcall(build.check_keyboard_programs, dir)
            T.eq(ok, false)
            T.contains(tostring(err), name .. " must not link to libxkbcommon")
            run({ "cc", src, "-o", dir .. "/" .. name })
        end
    end)
end)

return S
