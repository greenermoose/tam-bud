local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;"
    .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local build = require("tam_grow.build")
local serve = require("tam_grow.serve")
local sources = require("tam_grow.sources")
local S = T.suite("Grow source access and offline media")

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

local function init_repo(dir, files)
    run({ "git", "init", "-q", dir })
    for rel, content in pairs(files) do
        local full = dir .. "/" .. rel
        local parent = full:match("^(.+)/[^/]+$")
        if parent then run({ "mkdir", "-p", parent }) end
        P.write(full, content)
    end
    run({ "git", "-C", dir, "add", "." })
    run({ "git", "-C", dir, "commit", "-qm", "fixture" })
    return run({ "git", "-C", dir, "rev-parse", "HEAD" }):match("^%x+")
end

local function make_fixture(root, opts)
    opts = opts or {}
    local skip_optional = opts.skip_optional == true
    local version = opts.version or "0.8.1"
    local src_repos = root .. "/idol-repos"
    run({ "mkdir", "-p", src_repos })
    local pins = {}
    local active_components = {}
    for _, name in ipairs(build.components) do
        if not (skip_optional and build.optional_components and build.optional_components[name]) then
            active_components[#active_components + 1] = name
        end
    end
    -- Create tam-alot first so tam-bud/source-build.json can pin its exact SHA
    pins["tam-alot"] = init_repo(src_repos .. "/tam-alot", { ["README"] = "tam-alot\n" })
    for _, name in ipairs(active_components) do
        if name == "tam-bud" then
            pins[name] = init_repo(src_repos .. "/" .. name, {
                ["source-build.json"] = ('{"tam_alot_revision":"%s"}\n'):format(pins["tam-alot"]),
                ["docs/install-help.txt"] = "INSTALLATION HELP\nOffline test fixture.\n",
            })
        elseif name ~= "tam-alot" then
            pins[name] = init_repo(src_repos .. "/" .. name, { ["README"] = name .. "\n" })
        end
    end

    local lock_lines = {}
    for _, name in ipairs(active_components) do
        lock_lines[#lock_lines + 1] = name .. " " .. pins[name]
    end
    local deps_json = '{"schema":1,"cultivars":{"Bear Swamp":{"rootstocks":{"arch-systemd":{"groups":{"build_tools":["git","make"]}}}}}}\n'
    local rootstocks_json = '{"schema":1,"rootstocks":{"arch-systemd":{"status":"supported"}},"cultivars":{"Bear Swamp":{"rootstocks":["arch-systemd"]}}}\n'
    local comp_entries = {}
    for _, name in ipairs(active_components) do
        comp_entries[#comp_entries + 1] = ('"%s":"%s"'):format(name, pins[name])
    end
    local delivery_json = ('{"format":1,"version":"%s","components":{%s}}\n'):format(version, table.concat(comp_entries, ","))

    local product = init_repo(src_repos .. "/tamlinux", {
        ["VERSION"] = version .. "\n",
        ["CULTIVAR"] = "Bear Swamp\n",
        ["components.lock"] = table.concat(lock_lines, "\n") .. "\n",
        ["dependencies.json"] = deps_json,
        ["rootstocks.json"] = rootstocks_json,
        ["deliveries/tamlinux-" .. version .. ".json"] = delivery_json,
    })

    local pkg_cache = root .. "/pkg-cache"
    local sync_db = root .. "/sync-db"
    run({ "mkdir", "-p", pkg_cache, sync_db })
    P.write(sync_db .. "/core.db", "core-db-fixture\n")
    P.write(sync_db .. "/extra.db", "extra-db-fixture\n")
    P.write(pkg_cache .. "/git-2.49.0-1-x86_64.pkg.tar.zst", "fake-git-pkg-bytes\n")
    P.write(pkg_cache .. "/git-2.49.0-1-x86_64.pkg.tar.zst.sig", "fake-git-sig\n")
    P.write(pkg_cache .. "/make-1:4.4.1-2-x86_64.pkg.tar.zst", "fake-make-pkg-bytes\n")
    P.write(pkg_cache .. "/make-1:4.4.1-2-x86_64.pkg.tar.zst.sig", "fake-make-sig\n")

    return {
        src_repos = src_repos,
        pkg_cache = pkg_cache,
        sync_db = sync_db,
        product = product,
        pins = pins,
        repo_count = #active_components + 1,
    }
end

S.test("pack-media, fetch, and check-sources succeed from an empty cache", function()
    T.with_tempdir(function(root)
        local fx = make_fixture(root)
        local media = root .. "/usb-media"
        local packed = sources.pack_media({
            media = media,
            repos = fx.src_repos,
            pkg_cache = fx.pkg_cache,
            sync_db = fx.sync_db,
            pack_packages = { "git", "make" },
        })
        T.eq(packed.repos_packed, fx.repo_count)
        T.eq(packed.packages_packed, 2)
        T.eq(packed.version, "0.8.1")

        local target_repos = root .. "/empty-cache-repos"
        local fetched = sources.fetch({
            source = "media",
            media = media,
            repos = target_repos,
        })
        T.eq(fetched.repos_fetched, fx.repo_count)
        T.eq(fetched.product, fx.product)

        local checked = sources.check_sources({
            source = "media",
            media = media,
            repos = target_repos,
            check_packages = { "git", "make" },
            sig_verifier = function(pkg, sig)
                return P.read(sig) ~= "", nil
            end,
        })
        T.eq(checked.ok, true)
        T.eq(checked.repos_verified, fx.repo_count)
        T.eq(checked.packages_verified, 2)
    end)
end)

S.test("fetch finds a newer cultivar for a clone left by an earlier installation", function()
    T.with_tempdir(function(root)
        local fx = make_fixture(root)
        local source = fx.src_repos .. "/tamlinux"
        for _, name in ipairs(build.components) do
            run({ "git", "clone", "-q", "--bare", fx.src_repos .. "/" .. name, fx.src_repos .. "/" .. name .. ".git" })
        end
        run({ "ln", "-s", source .. "/.git", source .. ".git" })
        local repos = root .. "/repos"
        local function fetch(cultivar, base)
            return sources.fetch({ source = "internet", base_url = base or ("file://" .. fx.src_repos),
                repos = repos, cultivar = cultivar })
        end
        T.eq(fetch().product, fx.product)
        local function release(version)
            P.write(source .. "/VERSION", version .. "\n")
            run({ "git", "-C", source, "commit", "-qam", version })
            return run({ "git", "-C", source, "rev-parse", "HEAD" }):match("^%x+")
        end
        local by_commit = release("0.8.2")
        T.eq(fetch(by_commit).product, by_commit)
        local by_tag = release("0.8.3")
        run({ "git", "-C", source, "tag", "v0.8.3" })
        T.eq(fetch("0.8.3").product, by_tag)
        -- The clone's own HEAD stays where the earlier installation left it.
        T.eq(run({ "git", "-C", repos .. "/tamlinux", "rev-parse", "HEAD" }):match("^%x+"), fx.product)
        T.eq(fetch(by_commit, "file://" .. root .. "/absent").product, by_commit)

        -- grow/start.sh names an exact revision with --cultivar-ref.
        local by_ref = release("0.8.4")
        local function fetch_ref(ref, base)
            return sources.fetch({ source = "internet", base_url = base or ("file://" .. fx.src_repos),
                repos = repos, cultivar = "Bear Swamp", cultivar_ref = ref })
        end
        T.eq(fetch_ref(by_ref).product, by_ref)
        T.eq(fetch_ref(by_ref, "file://" .. root .. "/absent").product, by_ref)
        local ok, err = pcall(fetch_ref, ("0"):rep(40))
        T.eq(ok, false)
        T.contains(tostring(err), "Invalid cultivar revision")

        ok, err = pcall(fetch, "0.8.9")
        T.eq(ok, false)
        T.contains(tostring(err), "unknown cultivar '0.8.9'")
        ok, err = pcall(fetch, "0.8.9", "file://" .. root .. "/absent")
        T.eq(ok, false)
        T.contains(tostring(err), "unknown cultivar '0.8.9'")
        T.contains(tostring(err), "git fetch failed")
    end)
end)

S.test("a clone cut short is made again, and a damaged one is named", function()
    T.with_tempdir(function(root)
        local fx = make_fixture(root)
        for _, name in ipairs(build.components) do
            run({ "ln", "-s", name .. "/.git", fx.src_repos .. "/" .. name .. ".git" })
        end
        run({ "ln", "-s", "tamlinux/.git", fx.src_repos .. "/tamlinux.git" })
        local repos = root .. "/repos"
        local function fetch()
            return pcall(sources.fetch, { source = "internet", base_url = "file://" .. fx.src_repos, repos = repos })
        end
        -- What a power cut leaves: a clone that never got its name.
        run({ "mkdir", "-p", repos .. "/.tam-math.partial/.git" })
        P.write(repos .. "/.tam-math.partial/.git/HEAD", "")
        local ok, err = fetch()
        T.ok(ok, tostring(err))
        T.eq(P.run({ "test", "-e", repos .. "/.tam-math.partial" }).code, 1)

        local dir = repos .. "/tam-math"
        -- Objects as a small fetch leaves them, one file each, then emptied.
        run({ "sh", "-ec", 'cd "$0/.git"; mv objects/pack/*.pack "$1"; rm -f objects/pack/*; git unpack-objects -q <"$1";'
            .. ' find objects -type f -exec chmod u+w {} + -exec truncate -s 0 {} +', dir, root .. "/pack" })
        ok, err = fetch()
        T.eq(ok, false)
        T.contains(tostring(err), "Source: the copy in " .. dir)
        T.contains(tostring(err), "perhaps by a power cut")
        T.contains(tostring(err), "move " .. dir .. " away")
        T.not_contains(tostring(err), "confirm that")
        run({ "mv", dir, dir .. ".damaged" })
        ok, err = fetch()
        T.ok(ok, tostring(err))
    end)
end)

S.test("older cultivars without pins for later components resolve, pack, fetch, and verify", function()
    T.with_tempdir(function(root)
        local fx = make_fixture(root, { skip_optional = true, version = "0.8.5" })
        local resolved = build.revisions(fx.src_repos)
        T.eq(resolved["tam-moon"], nil)
        T.eq(resolved["tam-balm"], nil)
        T.eq(resolved["tam-lets"], nil)
        T.eq(resolved["tam-glot"], nil)
        T.eq(resolved["tam-taos"], nil)
        T.eq(resolved.tamlinux, fx.product)

        local media = root .. "/usb-media"
        local packed = sources.pack_media({
            media = media,
            repos = fx.src_repos,
            pkg_cache = fx.pkg_cache,
            sync_db = fx.sync_db,
            pack_packages = { "git", "make" },
        })
        T.eq(packed.repos_packed, fx.repo_count)

        local target_repos = root .. "/empty-cache-repos"
        local fetched = sources.fetch({
            source = "media",
            media = media,
            repos = target_repos,
        })
        T.eq(fetched.repos_fetched, fx.repo_count)

        local checked = sources.check_sources({
            source = "media",
            media = media,
            repos = target_repos,
            check_packages = { "git", "make" },
            sig_verifier = function(pkg, sig)
                return P.read(sig) ~= "", nil
            end,
        })
        T.eq(checked.ok, true)
        T.eq(checked.repos_verified, fx.repo_count)
    end)
end)

S.test("rejects interrupted or truncated copy on media with retry guidance", function()
    T.with_tempdir(function(root)
        local fx = make_fixture(root)
        local media = root .. "/usb-media"
        sources.pack_media({
            media = media,
            repos = fx.src_repos,
            pkg_cache = fx.pkg_cache,
            sync_db = fx.sync_db,
            pack_packages = { "git", "make" },
        })
        local target_repos = root .. "/empty-cache-repos"
        sources.fetch({ source = "media", media = media, repos = target_repos })

        -- Simulate an interrupted copy by truncating a staged package (epoch ':' sanitized to '_')
        P.write(media .. "/pkg/make-1_4.4.1-2-x86_64.pkg.tar.zst", "trunc")
        local ok, err = pcall(sources.check_sources, {
            source = "media",
            media = media,
            repos = target_repos,
            check_packages = { "git", "make" },
            sig_verifier = function() return true end,
        })
        T.eq(ok, false)
        T.contains(err, "pkg/make-1_4.4.1-2-x86_64.pkg.tar.zst")
        T.contains(err, "size mismatch")
        T.contains(err, "Source: media")
        T.contains(err, "Next action:")
    end)
end)

S.test("rejects missing component repository on media without remote fallback", function()
    T.with_tempdir(function(root)
        local fx = make_fixture(root)
        local media = root .. "/usb-media"
        sources.pack_media({
            media = media,
            repos = fx.src_repos,
            pkg_cache = fx.pkg_cache,
            sync_db = fx.sync_db,
            pack_packages = { "git", "make" },
        })
        run({ "rm", "-rf", media .. "/repos/tam-math.bundle", media .. "/media-manifest.json" })
        local ok, err = pcall(sources.fetch, {
            source = "media",
            media = media,
            repos = root .. "/empty-cache-repos",
        })
        T.eq(ok, false)
        T.contains(err, "repos/tam-math.bundle")
        T.contains(err, "Source: media")
        T.contains(err, "Next action:")
    end)
end)

S.test("rejects missing package signature on media", function()
    T.with_tempdir(function(root)
        local fx = make_fixture(root)
        local media = root .. "/usb-media"
        sources.pack_media({
            media = media,
            repos = fx.src_repos,
            pkg_cache = fx.pkg_cache,
            sync_db = fx.sync_db,
            pack_packages = { "git", "make" },
        })
        local target_repos = root .. "/empty-cache-repos"
        sources.fetch({ source = "media", media = media, repos = target_repos })

        run({ "rm", "-f", media .. "/pkg/git-2.49.0-1-x86_64.pkg.tar.zst.sig" })
        local ok, err = pcall(sources.check_sources, {
            source = "media",
            media = media,
            repos = target_repos,
            check_packages = { "git", "make" },
            sig_verifier = function() return true end,
        })
        T.eq(ok, false)
        T.contains(err, "git-2.49.0-1-x86_64.pkg.tar.zst.sig")
        T.contains(err, "Source: media")
    end)
end)

S.test("serve.resolve_http_path serves /pkg files and blocks traversal", function()
    T.with_tempdir(function(root)
        run({ "mkdir", "-p", root .. "/pkg" })
        P.write(root .. "/pkg/core.db", "ok")
        P.write(root .. "/secret.txt", "no")

        local p, err = serve.resolve_http_path(root, "/pkg/core.db")
        T.eq(err, nil)
        T.eq(p, root .. "/pkg/core.db")

        local p2, err2 = serve.resolve_http_path(root, "/pkg/../secret.txt")
        T.eq(p2, nil)
        T.eq(err2, "403 Forbidden")

        local p3, err3 = serve.resolve_http_path(root, "/pkg/missing.db")
        T.eq(p3, nil)
        T.eq(err3, "404 Not Found")
    end)
end)

S.test("pack_media README-OFFLINE.txt documents .bundle repos and tam-moon bootstrap", function()
    T.with_tempdir(function(root)
        local fx = make_fixture(root)
        local media = root .. "/usb-media"
        sources.pack_media({
            media = media,
            repos = fx.src_repos,
            pkg_cache = fx.pkg_cache,
            sync_db = fx.sync_db,
            pack_packages = { "git", "make" },
        })
        local readme = assert(P.read(media .. "/README-OFFLINE.txt"))
        T.contains(readme, "repos/*.bundle")
        T.contains(readme, "tam-moon.bundle")
        T.contains(readme, "libtam.bundle")
        T.contains(readme, "tam-bud.bundle")
        T.contains(readme, "make -C tam-moon && make -C tam-moon install")
        T.eq(readme:find("tam-bud.git", 1, true), nil)
    end)
end)

S.test("check_sources on void-runit refuses local and media sources", function()
    T.with_tempdir(function(root)
        local fx = make_fixture(root)
        local tamlinux_dir = fx.src_repos .. "/tamlinux"
        local deps_json = '{"schema":1,"cultivars":{"Bear Swamp":{"rootstocks":{"arch-systemd":{"groups":{"build_tools":["git","make"]}},"void-runit":{"groups":{"build_tools":["git","lua55"]}}}}}}\n'
        P.write(tamlinux_dir .. "/dependencies.json", deps_json)
        run({ "git", "-C", tamlinux_dir, "add", "dependencies.json" })
        run({ "git", "-C", tamlinux_dir, "commit", "-qm", "add void deps" })

        for _, src in ipairs({ "local", "media" }) do
            local ok, err = pcall(sources.check_sources, {
                source = src,
                repos = fx.src_repos,
                media = root .. "/media",
                rootstock = "void-runit",
            })
            T.eq(ok, false)
            T.contains(tostring(err), "Void packages")
            T.contains(tostring(err), "Arch packages only")
        end
    end)
end)

S.test("check_sources on gentoo-openrc refuses local/media and validates configured mirror without fallback", function()
    T.with_tempdir(function(root)
        local fx = make_fixture(root)
        local tamlinux_dir = fx.src_repos .. "/tamlinux"
        local deps_json = '{"schema":1,"cultivars":{"Bear Swamp":{"rootstocks":{"arch-systemd":{"groups":{"build_tools":["git","make"]}},"gentoo-openrc":{"groups":{"build_tools":["dev-vcs/git","dev-lang/tamlinux-lua"]}}}}}}\n'
        P.write(tamlinux_dir .. "/dependencies.json", deps_json)
        run({ "git", "-C", tamlinux_dir, "add", "dependencies.json" })
        run({ "git", "-C", tamlinux_dir, "commit", "-qm", "add gentoo deps" })
        run({ "git", "clone", "-q", "--bare", tamlinux_dir, fx.src_repos .. "/tamlinux.git" })

        for _, src in ipairs({ "local", "media" }) do
            local ok, err = pcall(sources.check_sources, {
                source = src,
                repos = fx.src_repos,
                media = root .. "/media",
                rootstock = "gentoo-openrc",
            })
            T.eq(ok, false)
            T.contains(tostring(err), "Gentoo packages")
            T.contains(tostring(err), "Arch packages only")
            T.contains(tostring(err), "--pkg-url")
        end

        -- Configured mirror URL validation rejects bad schemes and traversal.
        for _, bad in ipairs({ "ftp://mirror/gentoo", "file://relative/path", "http://host/a/../b", "http://host/a?q=1", "" }) do
            local ok = pcall(sources.validate_gentoo_mirror_url, bad)
            T.eq(ok, false, "expected invalid mirror URL: " .. bad)
        end

        -- Missing Packages index fails loudly with mirror-operator guidance.
        local mirror = root .. "/gentoo-mirror"
        run({ "mkdir", "-p", mirror .. "/" .. sources.gentoo_binhost_rel })
        local ok, err = pcall(sources.check_sources, {
            source = "internet",
            base_url = "file://" .. fx.src_repos,
            pkg_url = "file://" .. mirror,
            repos = fx.src_repos,
            rootstock = "gentoo-openrc",
        })
        T.eq(ok, false)
        T.contains(tostring(err), sources.gentoo_binhost_rel .. "/Packages")
        T.contains(tostring(err), "mirror operator")
        T.contains(tostring(err), "will not fall back upstream")

        -- Present Packages index passes alongside independent public Git probe.
        P.write(mirror .. "/" .. sources.gentoo_binhost_rel .. "/Packages", "PACKAGES: 1\n")
        local checked = sources.check_sources({
            source = "internet",
            base_url = "file://" .. fx.src_repos,
            pkg_url = "file://" .. mirror .. "/",
            repos = fx.src_repos,
            rootstock = "gentoo-openrc",
        })
        T.eq(checked.ok, true)
        T.eq(checked.packages_verified, 2)
        T.eq(checked.pkg_url, "file://" .. mirror)
    end)
end)

return S
