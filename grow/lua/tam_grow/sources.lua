-- Acquire, pack, and verify Grow installation sources across Internet, local link, and offline media.
local fs = require("tam.posix")
local files = require("tam_grow.files")
local json = require("tam.json")
local proc = require("tam.proc")
local build = require("tam_grow.build")
local preflight = require("tam_grow.preflight")

local M = {}

M.default_internet_base = "https://github.com/greenermoose"
M.default_git_url = "git://127.0.0.1:9418"
M.default_pkg_url = "http://127.0.0.1:8079/pkg"
M.manifest_name = "media-manifest.json"
M.help_name = "install-help.txt"
M.gentoo_binhost_rel = "releases/amd64/binpackages/23.0/x86-64"

local json_format = { sort_keys = true, ensure_ascii = true }

local function trim(text)
    return (tostring(text or ""):match("^%s*(.-)%s*$"))
end

local function git_env()
    return {
        PATH = "/usr/bin:/bin",
        LC_ALL = "C.UTF-8",
        GIT_TERMINAL_PROMPT = "0",
        GIT_NO_LAZY_FETCH = "1",
    }
end

local function base_env()
    return {
        PATH = "/usr/bin:/bin",
        LC_ALL = "C.UTF-8",
    }
end

local function source_error(item, source_label, next_action, detail)
    local lines = {
        "source verification failed:",
        "  Missing/damaged item: " .. tostring(item),
        "  Source: " .. tostring(source_label),
    }
    if detail and trim(detail) ~= "" then
        lines[#lines + 1] = "  Detail: " .. trim(detail)
    end
    lines[#lines + 1] = "  Next action: " .. tostring(next_action)
    error(table.concat(lines, "\n"), 0)
end

local function validate_source(source)
    if source == "internet" or source == "local" or source == "media" then
        return source
    end
    error("unknown source '" .. tostring(source) .. "' (expected internet, local, or media)", 0)
end

local function source_label(source, opts)
    if source == "media" then
        return "media (" .. tostring(opts.media or "unspecified") .. ")"
    elseif source == "local" then
        return "local (" .. tostring(opts.git_url or M.default_git_url) .. ")"
    end
    return "internet (" .. tostring(opts.base_url or M.default_internet_base) .. ")"
end

local function retry_hint(source, opts, kind)
    if source == "media" then
        local dir = opts.media or "<media-dir>"
        if kind == "manifest" or kind == "damaged" then
            return ("re-copy the offline kit onto removable media from an idol host (tam grow pack-media --media %s) and re-run without network access"):format(dir)
        end
        return ("add the missing item to %s on an idol host (tam grow pack-media --media %s) and re-run tam grow check-sources --source media --media %s"):format(dir, dir, dir)
    elseif source == "local" then
        return "confirm the idol host's transient HTTP/Git units and SSH reverse tunnel (ExitOnForwardFailure=yes) are active, then retry"
    end
    local base = (opts.base_url or M.default_internet_base):gsub("/+$", "")
    if base ~= M.default_internet_base then
        return "confirm that " .. base .. " can be reached and holds every pinned commit, then retry"
    end
    return "confirm Internet connectivity and public mirror access, then retry with --source internet"
end

local function sha256_file(path)
    local result = proc.run({ "/usr/bin/sha256sum", "--", path }, { env = base_env(), capture = true })
    assert(result.code == 0, "sha256sum failed for " .. path .. ": " .. trim(result.stderr))
    local digest = result.stdout:match("^([a-f0-9]+)%s")
    assert(digest and #digest == 64, "unexpected sha256sum output for " .. path)
    return digest
end

local function file_size(path)
    local info = assert(fs.lstat(path), "cannot stat file: " .. path)
    assert(info.is_file, "expected a regular file: " .. path)
    return info.size
end

local function copy_file(src, dst)
    assert(fs.makedirs(fs.dirname(dst)))
    local result = proc.run({ "/bin/cp", "-f", "--preserve=timestamps", "--", src, dst },
        { env = base_env(), capture = true })
    assert(result.code == 0, ("copy failed (%s -> %s): %s"):format(src, dst, trim(result.stderr)))
end

-- Git leaves small fetches to the system to write later. After a power cut they
-- would be empty files that Git takes for complete ones.
local function run_git(args)
    local argv = { "/usr/bin/git", "-c", "core.fsync=all" }
    for _, v in ipairs(args) do argv[#argv + 1] = v end
    return proc.run(argv, { env = git_env(), capture = true })
end

local function has_commit(repo_dir, sha)
    if not fs.is_dir(repo_dir) then return false end
    local res = run_git({ "-C", repo_dir, "cat-file", "-e", sha .. "^{commit}" })
    return res.code == 0
end

-- Say so when the copy here is at fault, not the place it came from.
local function check_copy(name, dir)
    local res = run_git({ "-C", dir, "fsck", "--no-dangling", "--no-progress" })
    if res.code ~= 0 then
        source_error(name, "the copy in " .. dir, "move " .. dir .. " away, then retry",
            "this copy is damaged, perhaps by a power cut. Git says: "
                .. (trim(res.stderr):match("^[^\n]+") or "exit " .. res.code))
    end
end

local function repo_url(source, name, opts)
    if source == "media" then
        local media = assert(opts.media, "--media DIR is required when --source media")
        local bundle = fs.join(media, "repos/" .. name .. ".bundle")
        if fs.is_file(bundle) then return bundle end
        local bare = fs.join(media, "repos/" .. name .. ".git")
        if fs.is_dir(bare) then return bare end
        local plain = fs.join(media, "repos/" .. name)
        if fs.is_dir(plain) then return plain end
        source_error("repos/" .. name .. ".bundle", source_label(source, opts), retry_hint(source, opts),
            "repository bundle is absent from removable media")
    elseif source == "local" then
        local base = (opts.git_url or M.default_git_url):gsub("/+$", "")
        return base .. "/" .. name
    end
    local base = (opts.base_url or M.default_internet_base):gsub("/+$", "")
    return base .. "/" .. name .. ".git"
end

local function fetch_refs(dst_dir, url)
    return run_git({ "-C", dst_dir, "fetch", "--no-tags", "--", url, "refs/heads/*:refs/remotes/source/*",
        "refs/tags/*:refs/tags/*" })
end

local function fetch_repo(source, name, dst_dir, expected_commit, opts)
    local label = source_label(source, opts)
    local url = repo_url(source, name, opts)
    if not fs.is_dir(fs.join(dst_dir, ".git")) then
        assert(fs.makedirs(fs.dirname(dst_dir)))
        -- It gets its name once it is complete and on the disk.
        local partial = fs.join(fs.dirname(dst_dir), "." .. name .. ".partial")
        if fs.lexists(partial) then assert(fs.rmtree(partial)) end
        local res = run_git({ "clone", "--no-checkout", "--", url, partial })
        if res.code ~= 0 then
            source_error(name, label, retry_hint(source, opts),
                "git clone failed from " .. url .. ": " .. trim(res.stderr))
        end
        files.sync_filesystem(partial)
        local moved, message = fs.rename(partial, dst_dir)
        if not moved then
            fs.rmtree(partial)
            error(("cannot put the %s clone in %s: %s"):format(name, dst_dir, tostring(message)), 0)
        end
    end
    if expected_commit then
        if not has_commit(dst_dir, expected_commit) then
            local res = run_git({ "-C", dst_dir, "fetch", "--no-tags", "--", url, expected_commit })
            if res.code ~= 0 or not has_commit(dst_dir, expected_commit) then
                fetch_refs(dst_dir, url)
            end
        end
        if not has_commit(dst_dir, expected_commit) then
            check_copy(name, dst_dir)
            source_error(name .. " (" .. expected_commit .. ")", label, retry_hint(source, opts),
                "locked commit is missing after fetching from " .. url)
        end
    end
end

-- A clone left by an earlier installation may predate the requested cultivar.
local function resolve_fetched(source, dir, opts)
    local ok, product = pcall(build.resolve_cultivar_ref, dir, opts.cultivar, opts.cultivar_ref)
    if ok then return product end
    local reason = tostring(product)
    if not reason:find("^unknown cultivar ") and not reason:find("^Invalid cultivar revision: ") then
        error(product, 0)
    end
    local url = repo_url(source, "tamlinux", opts)
    local res = fetch_refs(dir, url)
    ok, product = pcall(build.resolve_cultivar_ref, dir, opts.cultivar, opts.cultivar_ref)
    if ok then return product end
    check_copy("tamlinux", dir)
    if res.code == 0 then error(product, 0) end
    source_error("tamlinux", source_label(source, opts), retry_hint(source, opts),
        tostring(product) .. "; git fetch failed from " .. url .. ": " .. trim(res.stderr))
end

local function verify_delivery_consistency(tamlinux_dir, product, pins, label, opts, source)
    local ver_res = run_git({ "-C", tamlinux_dir, "show", "--end-of-options", product .. ":VERSION" })
    if ver_res.code ~= 0 then return nil end
    local version = trim(ver_res.stdout)
    if version == "" then return nil end
    local delivery_path = "deliveries/tamlinux-" .. version .. ".json"
    local del_res = run_git({ "-C", tamlinux_dir, "show", "--end-of-options", product .. ":" .. delivery_path })
    if del_res.code ~= 0 then return version end
    local delivery = json.decode(del_res.stdout)
    local comps = delivery.components or {}
    for _, name in ipairs(build.components) do
        if comps[name] and comps[name] ~= pins[name] then
            source_error(name .. " (delivery mismatch)", label, retry_hint(source, opts),
                ("components.lock has %s but %s has %s"):format(pins[name], delivery_path, comps[name]))
        end
    end
    return version
end

local function verify_media_manifest(media_dir, opts)
    local label = source_label("media", opts)
    local manifest_path = fs.join(media_dir, M.manifest_name)
    if not fs.is_file(manifest_path) then
        source_error(M.manifest_name, label, retry_hint("media", opts, "manifest"),
            "media manifest is missing")
    end
    local ok_decode, data = pcall(json.decode, assert(fs.read_file(manifest_path)))
    if not ok_decode or type(data) ~= "table" or type(data.files) ~= "table" then
        source_error(M.manifest_name, label, retry_hint("media", opts, "damaged"),
            "media manifest is unreadable or corrupted")
    end
    local help_path = fs.join(media_dir, M.help_name)
    if not fs.is_file(help_path) then
        source_error(M.help_name, label, retry_hint("media", opts),
            "offline installation help file is missing from media")
    end
    local checked = 0
    local paths = {}
    for rel in pairs(data.files) do paths[#paths + 1] = rel end
    table.sort(paths)
    for _, rel in ipairs(paths) do
        local rec = data.files[rel]
        assert(not rel:find("^/") and not ("/" .. rel .. "/"):find("/../", 1, true),
            "unsafe manifest path: " .. rel)
        local full = fs.join(media_dir, rel)
        if not fs.is_file(full) then
            source_error(rel, label, retry_hint("media", opts, "damaged"),
                "file listed in media-manifest.json is missing (interrupted or incomplete copy)")
        end
        local actual_size = file_size(full)
        if rec.size and actual_size ~= rec.size then
            source_error(rel, label, retry_hint("media", opts, "damaged"),
                ("size mismatch: expected %d bytes, found %d bytes (truncated copy)"):format(rec.size, actual_size))
        end
        local actual_sha = sha256_file(full)
        if actual_sha ~= rec.sha256 then
            source_error(rel, label, retry_hint("media", opts, "damaged"),
                ("SHA-256 mismatch: expected %s, found %s"):format(tostring(rec.sha256), actual_sha))
        end
        checked = checked + 1
    end
    return data, checked
end

local function walk_files(root, rel_prefix, out)
    local dir = rel_prefix == "" and root or fs.join(root, rel_prefix)
    local entries = assert(fs.listdir(dir))
    table.sort(entries)
    for _, name in ipairs(entries) do
        local rel = rel_prefix == "" and name or (rel_prefix .. "/" .. name)
        local full = fs.join(root, rel)
        local info = assert(fs.lstat(full))
        if info.is_dir then
            walk_files(root, rel, out)
        elseif info.is_file then
            out[#out + 1] = rel
        end
    end
end

local function pkg_basename_matches(filename, pkg_name)
    if filename:sub(-4) == ".sig" then return false end
    if not filename:find("%.pkg%.tar") then return false end
    local prefix = pkg_name .. "-"
    if filename:sub(1, #prefix) ~= prefix then return false end
    local rest = filename:sub(#prefix + 1)
    return rest:match("^%d") ~= nil or rest:match("^r%d") ~= nil or rest:match("^v%d") ~= nil
end

local function installed_version(pkg_name)
    local res = proc.run({ "/usr/bin/pacman", "-Q", "--", pkg_name }, { env = base_env(), capture = true })
    if res.code ~= 0 then return nil end
    local _, ver = trim(res.stdout):match("^(%S+)%s+(%S+)$")
    return ver
end

local function media_safe_name(filename)
    return (filename:gsub(":", "_"))
end

local function find_cached_package(pkg_cache, pkg_name)
    if not fs.is_dir(pkg_cache) then return nil end
    local ver = installed_version(pkg_name)
    local entries = assert(fs.listdir(pkg_cache))
    table.sort(entries)
    if ver then
        local exact_prefix = pkg_name .. "-" .. ver .. "-"
        local safe_prefix = media_safe_name(exact_prefix)
        for _, name in ipairs(entries) do
            if (name:sub(1, #exact_prefix) == exact_prefix or name:sub(1, #safe_prefix) == safe_prefix)
                and name:sub(-4) ~= ".sig" and name:find("%.pkg%.tar") then
                return name
            end
        end
    end
    local fallback
    for _, name in ipairs(entries) do
        if pkg_basename_matches(name, pkg_name) then
            fallback = name
        end
    end
    return fallback
end

local function verify_pacman_sig_policy(pacman_conf, label, source, opts)
    local conf_path = pacman_conf or "/etc/pacman.conf"
    if not fs.is_file(conf_path) then return end
    local content = assert(fs.read_file(conf_path))
    for line in content:gmatch("[^\n]+") do
        local stripped = trim(line:match("^[^#]*"))
        if stripped:match("^SigLevel%s*=") and stripped:find("Never", 1, true) then
            source_error(conf_path, label, retry_hint(source, opts),
                "Pacman signature verification is disabled (" .. stripped .. ")")
        end
    end
end

local function verify_pkg_signature(pkg_path, sig_path, opts, label)
    if not fs.is_file(sig_path) then
        source_error(fs.basename(sig_path), label, retry_hint("media", opts),
            "detached GPG signature (.sig) is missing for " .. fs.basename(pkg_path))
    end
    if opts.sig_verifier then
        local ok, detail = opts.sig_verifier(pkg_path, sig_path)
        if not ok then
            source_error(fs.basename(pkg_path), label, retry_hint("media", opts, "damaged"),
                detail or "package signature verification failed")
        end
        return
    end
    local res = proc.run({ "/usr/bin/pacman-key", "--verify", sig_path, pkg_path },
        { env = base_env(), capture = true })
    if res.code ~= 0 then
        source_error(fs.basename(pkg_path), label, retry_hint("media", opts, "damaged"),
            "pacman-key --verify failed: " .. trim(res.stderr ~= "" and res.stderr or res.stdout))
    end
end

function M.fetch(opts)
    local source = validate_source(opts.source or "internet")
    local label = source_label(source, opts)
    local repos_dir = assert(opts.repos, "--repos DIR is required")
    if source == "media" then
        local media = assert(opts.media, "--media DIR is required when --source media")
        if not fs.is_dir(media) then
            source_error(media, label, retry_hint(source, opts), "removable media directory does not exist")
        end
        if fs.is_file(fs.join(media, M.manifest_name)) then
            verify_media_manifest(media, opts)
        end
    end

    assert(fs.makedirs(repos_dir))
    local tamlinux_dir = fs.join(repos_dir, "tamlinux")
    fetch_repo(source, "tamlinux", tamlinux_dir, nil, opts)
    local product = resolve_fetched(source, tamlinux_dir, opts)
    local pins = build.locked_components(tamlinux_dir, product)
    local version = verify_delivery_consistency(tamlinux_dir, product, pins, label, opts, source)

    local fetched_count = 1
    for _, name in ipairs(build.components) do
        local commit = pins[name]
        if not commit then
            if not (build.optional_components and build.optional_components[name]) then
                source_error(name, label, retry_hint(source, opts), "component missing from components.lock")
            end
        else
            fetch_repo(source, name, fs.join(repos_dir, name), commit, opts)
            fetched_count = fetched_count + 1
        end
    end

    local bud_res = run_git({ "-C", fs.join(repos_dir, "tam-bud"), "show",
        pins["tam-bud"] .. ":source-build.json" })
    if bud_res.code == 0 then
        local bud = json.decode(bud_res.stdout)
        if bud.tam_alot_revision and bud.tam_alot_revision ~= pins["tam-alot"] then
            source_error("tam-alot (" .. pins["tam-alot"] .. ")", label, retry_hint(source, opts),
                "tam-alot lock does not match tam-bud/source-build.json")
        end
    end

    return {
        source = source,
        repos = repos_dir,
        version = version or "unknown",
        product = product,
        repos_fetched = fetched_count,
    }
end

function M.validate_gentoo_mirror_url(pkg_url)
    if type(pkg_url) ~= "string" then
        error("invalid mirror URL (expected http://, https://, or file:// URL)", 0)
    end
    local cleaned = trim(pkg_url):gsub("/+$", "")
    if cleaned == "" or cleaned:find("[%s%c?#]") or ("/" .. cleaned .. "/"):find("/../", 1, true) then
        error("invalid mirror URL: " .. tostring(pkg_url), 0)
    end
    if cleaned:sub(1, 7) == "file://" then
        local path = cleaned:sub(8)
        if path:sub(1, 1) ~= "/" or path == "/" then
            error("invalid file:// mirror URL (expected absolute path): " .. cleaned, 0)
        end
        return cleaned, "file"
    end
    if cleaned:sub(1, 7) == "http://" or cleaned:sub(1, 8) == "https://" then
        local rest = cleaned:match("^https?://(.+)$")
        if not rest or rest == "" then
            error("invalid mirror URL: " .. cleaned, 0)
        end
        return cleaned, "http"
    end
    error("unsupported mirror URL scheme (expected http://, https://, or file://): " .. cleaned, 0)
end

M.portage_mirror = require("tam_rootstock.source").portage_mirror

-- The emerge command that installs from a chosen mirror or USB folder only.
function M.gentoo_emerge(mirror)
    local argv = { "/usr/bin/env", "GENTOO_MIRRORS=" .. M.portage_mirror(mirror) }
    table.move(require("tam_rootstock.source").portage_from(mirror .. "/" .. M.gentoo_binhost_rel), 1, 6, 3, argv)
    argv[#argv + 1] = "/usr/bin/emerge"
    return argv
end

-- The words to put in front of apk, xbps-install or pacman, so that it installs
-- from this mirror. Without one there are none, and the system's own is used.
function M.site_words(rootstock, pkg_url)
    if not pkg_url or trim(pkg_url) == "" then return {} end
    local name = rootstock == "alpine-openrc" and "alpine" or (rootstock == "void-runit" and "void" or "arch")
    return require("tam_rootstock.source").site_from(require("tam_rootstock." .. name),
        (M.validate_gentoo_mirror_url(pkg_url)))
end

local function verify_gentoo_mirror(pkg_url, label, opts)
    local base, scheme = M.validate_gentoo_mirror_url(pkg_url)
    local index_rel = M.gentoo_binhost_rel .. "/Packages"
    local index_url = base .. "/" .. index_rel
    local mirror_hint = "confirm the configured Gentoo mirror is reachable and ask the mirror operator to replenish missing files; Tamlinux will not fall back upstream"
    if opts.mirror_probe then
        local ok, detail = opts.mirror_probe(index_url)
        if not ok then
            source_error(index_rel, "gentoo mirror (" .. base .. ")", mirror_hint, detail or "mirror check failed")
        end
        return base
    end
    if scheme == "file" then
        local index_path = base:sub(8) .. "/" .. index_rel
        if not fs.is_file(index_path) then
            source_error(index_rel, "gentoo mirror (" .. base .. ")", mirror_hint,
                "binary package index is missing at " .. index_path)
        end
        return base
    end
    local probe = proc.run({ "/usr/bin/curl", "-fsSI", "--max-time", "10", index_url },
        { env = base_env(), capture = true })
    if probe.code ~= 0 then
        source_error(index_rel, "gentoo mirror (" .. base .. ")", mirror_hint,
            "Gentoo mirror probe failed: " .. trim(probe.stderr ~= "" and probe.stderr or probe.stdout))
    end
    return base
end

function M.check_sources(opts)
    local source = validate_source(opts.source or "internet")
    local label = source_label(source, opts)
    local repos_dir = assert(opts.repos, "--repos DIR is required")
    local tamlinux_dir = build.cultivar_repo_path(repos_dir, opts.cultivar_repo)

    if not fs.is_dir(fs.join(tamlinux_dir, ".git")) then
        source_error("tamlinux", label, retry_hint(source, opts),
            "local tamlinux repository is missing in " .. repos_dir)
    end
    local product = build.resolve_cultivar_ref(tamlinux_dir, opts.cultivar, opts.cultivar_ref or "HEAD")
    local pins = build.locked_components(tamlinux_dir, product)
    local version = verify_delivery_consistency(tamlinux_dir, product, pins, label, opts, source)

    local verified_count = 1
    for _, name in ipairs(build.components) do
        local commit = pins[name]
        if not commit then
            if not (build.optional_components and build.optional_components[name]) then
                source_error(name, label, retry_hint(source, opts), "component missing from components.lock")
            end
        else
            local comp_dir = fs.join(repos_dir, name)
            if not fs.is_dir(fs.join(comp_dir, ".git")) then
                source_error(name, label, retry_hint(source, opts), "component repository missing in " .. repos_dir)
            end
            if not has_commit(comp_dir, commit) then
                source_error(name .. " (" .. commit .. ")", label, retry_hint(source, opts),
                    "locked commit is missing from " .. comp_dir)
            end
            verified_count = verified_count + 1
        end
    end

    local bud_res = run_git({ "-C", fs.join(repos_dir, "tam-bud"), "show",
        pins["tam-bud"] .. ":source-build.json" })
    if bud_res.code == 0 then
        local bud = json.decode(bud_res.stdout)
        if bud.tam_alot_revision and bud.tam_alot_revision ~= pins["tam-alot"] then
            source_error("tam-alot (" .. pins["tam-alot"] .. ")", label, retry_hint(source, opts),
                "tam-alot lock does not match tam-bud/source-build.json")
        end
    end

    local stock = opts.rootstock or preflight.detect_rootstock("/")
    local alpine = stock == "alpine-openrc"
    local void = stock == "void-runit"
    local gentoo = stock == "gentoo-openrc"
    if (alpine or void or gentoo) and source ~= "internet" then
        local distro = alpine and "Alpine" or (void and "Void" or "Gentoo")
        local hint = gentoo and "use --source internet (with optional --pkg-url for a Gentoo mirror)"
            or "use --source internet"
        source_error(distro .. " packages", label, hint, "this source carries Arch packages only")
    end
    local packages = preflight.cultivar_dependencies(tamlinux_dir, product,
        (alpine or void or gentoo) and stock or nil) or {}
    local files_checked = 0
    local pkgs_verified = 0
    local mirror_url = nil

    if source == "media" then
        local media = assert(opts.media, "--media DIR is required when --source media")
        local _, count = verify_media_manifest(media, opts)
        files_checked = count
        local pkg_dir = fs.join(media, "pkg")
        if not fs.is_dir(pkg_dir) then
            source_error("pkg/", label, retry_hint(source, opts), "package directory missing from media")
        end
        local required_pkgs = opts.check_packages or packages
        for _, pkg_name in ipairs(required_pkgs) do
            local found = find_cached_package(pkg_dir, pkg_name)
            if not found then
                source_error("pkg/" .. pkg_name, label, retry_hint(source, opts),
                    "required Arch package is missing from removable media")
            end
            local pkg_path = fs.join(pkg_dir, found)
            local sig_path = pkg_path .. ".sig"
            if opts.verify_sigs ~= false then
                verify_pkg_signature(pkg_path, sig_path, opts, label)
            end
            pkgs_verified = pkgs_verified + 1
        end
    elseif source == "local" then
        verify_pacman_sig_policy(opts.pacman_conf, label, source, opts)
        local git_url = (opts.git_url or M.default_git_url):gsub("/+$", "")
        local git_probe = run_git({ "ls-remote", git_url .. "/tamlinux", "HEAD" })
        if git_probe.code ~= 0 then
            source_error(git_url .. "/tamlinux", label, retry_hint(source, opts),
                "git ls-remote failed: " .. trim(git_probe.stderr))
        end
        local pkg_url = (opts.pkg_url or M.default_pkg_url):gsub("/+$", "")
        local http_probe = proc.run({ "/usr/bin/curl", "-fsS", "--max-time", "10", pkg_url .. "/core.db",
            "-o", "/dev/null" }, { env = base_env(), capture = true })
        if http_probe.code ~= 0 then
            source_error(pkg_url .. "/core.db", label, retry_hint(source, opts),
                "local HTTP package mirror probe failed: " .. trim(http_probe.stderr))
        end
        pkgs_verified = #packages
    elseif source == "internet" then
        if not gentoo then
            verify_pacman_sig_policy(opts.pacman_conf, label, source, opts)
        end
        local base = (opts.base_url or M.default_internet_base):gsub("/+$", "")
        local git_probe = run_git({ "ls-remote", base .. "/tamlinux.git", "HEAD" })
        if git_probe.code ~= 0 then
            source_error(base .. "/tamlinux.git", label, retry_hint(source, opts),
                "public Git probe failed: " .. trim(git_probe.stderr))
        end
        if gentoo and opts.pkg_url then
            mirror_url = verify_gentoo_mirror(opts.pkg_url, label, opts)
        end
        pkgs_verified = #packages
    end

    return {
        ok = true,
        source = source,
        version = version or "unknown",
        product = product,
        repos_verified = verified_count,
        files_checked = files_checked,
        packages_verified = pkgs_verified,
        pkg_url = mirror_url,
    }
end

local offline_readme_template = [[TAMLINUX OFFLINE INSTALL-FEST MEDIA

Version: %s
Product commit: %s

This removable media contains the complete public inputs required to verify
and grow Tamlinux with all target network interfaces disabled:

  install-help.txt       Plain-text troubleshooting and bootstrap guide
  media-manifest.json    SHA-256 and byte-size manifest of every file
  repos/*.bundle         Git bundles of tamlinux and all pinned components
  pkg/                   Signed Arch Linux packages (.pkg.tar.* + .sig) and DBs

STEPS ON THE TARGET (NETWORKING DISABLED)

  1. Mount this media read-only (for example at /mnt/tam-media).
  2. Clone tam-moon, libtam, and tam-bud into a working directory and install
     tam-moon to ~/.local so stock Lua 5.5 can load ffi.so and bit.so:
       git clone /mnt/tam-media/repos/tam-moon.bundle tam-moon
       git clone /mnt/tam-media/repos/libtam.bundle libtam
       git clone /mnt/tam-media/repos/tam-bud.bundle tam-bud
       make -C tam-moon && make -C tam-moon install
  3. Fetch and verify all pinned sources into an empty cache directory:
       lua -E tam-bud/grow/main.lua fetch --source media \
         --media /mnt/tam-media --repos /tmp/tam-repos
       lua -E tam-bud/grow/main.lua check-sources --source media \
         --media /mnt/tam-media --repos /tmp/tam-repos
  4. If any file is reported missing or damaged, re-copy the kit on an idol
     host with `tam grow pack-media` and retry without going online.
]]

function M.pack_media(opts)
    local media_dir = assert(opts.media, "--media DIR is required")
    local repos_dir = assert(opts.repos, "--repos DIR is required")
    local pkg_cache = opts.pkg_cache or "/var/cache/pacman/pkg"
    local sync_db = opts.sync_db or "/var/lib/pacman/sync"

    local tamlinux_dir = build.cultivar_repo_path(repos_dir, opts.cultivar_repo)
    local pins = build.revisions(repos_dir, opts.cultivar_repo, opts.cultivar_ref or "HEAD", opts.cultivar)
    local product = pins.tamlinux
    local ver_res = run_git({ "-C", tamlinux_dir, "show", "--end-of-options", product .. ":VERSION" })
    local version = ver_res.code == 0 and trim(ver_res.stdout) or "unknown"

    assert(fs.makedirs(fs.join(media_dir, "repos")))
    assert(fs.makedirs(fs.join(media_dir, "pkg")))

    local help_src = opts.install_help
        or fs.join(fs.join(repos_dir, "tam-bud"), "docs/" .. M.help_name)
    assert(fs.is_file(help_src), "install-help.txt not found at " .. help_src)
    copy_file(help_src, fs.join(media_dir, M.help_name))

    local readme_path = fs.join(media_dir, "README-OFFLINE.txt")
    local readme_fh = assert(io.open(readme_path, "wb"))
    readme_fh:write(offline_readme_template:format(version, product))
    readme_fh:close()

    local repo_names = { "tamlinux" }
    for _, name in ipairs(build.components) do
        if pins[name] then repo_names[#repo_names + 1] = name end
    end
    for _, name in ipairs(repo_names) do
        local src = name == "tamlinux" and tamlinux_dir or fs.join(repos_dir, name)
        local dst = fs.join(media_dir, "repos/" .. name .. ".bundle")
        if fs.lexists(dst) then assert(fs.unlink(dst)) end
        local expected = pins[name]
        local res = run_git({ "-C", src, "bundle", "create", dst, "--all" })
        assert(res.code == 0, ("git bundle create failed for %s: %s"):format(name, trim(res.stderr)))
        local verify_res = run_git({ "-C", src, "bundle", "verify", dst })
        assert(verify_res.code == 0, ("git bundle verify failed for %s: %s"):format(name, trim(verify_res.stderr)))
        assert(has_commit(src, expected), ("source repo %s is missing commit %s"):format(name, expected))
    end

    if fs.is_dir(sync_db) then
        for _, db_name in ipairs({ "core.db", "extra.db" }) do
            local db_src = fs.join(sync_db, db_name)
            if fs.is_file(db_src) then
                copy_file(db_src, fs.join(media_dir, "pkg/" .. db_name))
            end
        end
    end

    local pkg_list = opts.pack_packages or preflight.cultivar_dependencies(tamlinux_dir, product) or {}
    local seen_pkg = {}
    local all_pkgs = {}
    for _, name in ipairs(pkg_list) do
        if not seen_pkg[name] then seen_pkg[name] = true; all_pkgs[#all_pkgs + 1] = name end
    end
    for _, name in ipairs(opts.extra_pkg or {}) do
        if not seen_pkg[name] then seen_pkg[name] = true; all_pkgs[#all_pkgs + 1] = name end
    end

    local packed_pkgs = {}
    local missing_pkgs = {}
    for _, pkg_name in ipairs(all_pkgs) do
        local found = find_cached_package(pkg_cache, pkg_name)
        if not found then
            missing_pkgs[#missing_pkgs + 1] = pkg_name
        else
            local safe_name = media_safe_name(found)
            local src_pkg = fs.join(pkg_cache, found)
            local dst_pkg = fs.join(media_dir, "pkg/" .. safe_name)
            copy_file(src_pkg, dst_pkg)
            local src_sig = src_pkg .. ".sig"
            if fs.is_file(src_sig) then
                copy_file(src_sig, dst_pkg .. ".sig")
            elseif opts.require_sigs ~= false then
                missing_pkgs[#missing_pkgs + 1] = found .. ".sig"
            end
            packed_pkgs[#packed_pkgs + 1] = safe_name
        end
    end
    if #missing_pkgs > 0 and opts.allow_missing_pkgs ~= true then
        source_error(table.concat(missing_pkgs, ", "), "pkg-cache (" .. pkg_cache .. ")",
            "download missing packages into the idol cache (pacman -Sw --cachedir " .. pkg_cache .. " ...) and re-run pack-media",
            "one or more required Arch packages or signatures are absent from the local cache")
    end

    local manifest_path = fs.join(media_dir, M.manifest_name)
    if fs.lexists(manifest_path) then fs.unlink(manifest_path) end
    local all_files = {}
    walk_files(media_dir, "", all_files)
    local file_map = {}
    for _, rel in ipairs(all_files) do
        local full = fs.join(media_dir, rel)
        file_map[rel] = {
            size = file_size(full),
            sha256 = sha256_file(full),
        }
    end
    local manifest_doc = {
        schema = 1,
        version = version,
        product = product,
        components = pins,
        packages = packed_pkgs,
        files = file_map,
    }
    local fh = assert(io.open(manifest_path, "wb"))
    fh:write(json.encode(manifest_doc, json_format) .. "\n")
    fh:close()

    return {
        media = media_dir,
        version = version,
        product = product,
        repos_packed = #repo_names,
        packages_packed = #packed_pkgs,
        files_recorded = #all_files,
    }
end

return M
