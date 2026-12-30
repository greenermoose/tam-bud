-- Publish defaults for an installed source session without replacing settings.
local bit = require("bit")
local ffi = require("ffi")
local fs = require("tam.posix")
local json = require("tam.json")
local proc = require("tam.proc")
local sha256 = require("tam.sha256")
local files = require("tam_grow.files")

local M = {}
local C = ffi.C
local limit = 1024 * 1024
local private_directory = tonumber("700", 8)
local standard_mode = tonumber("777", 8)
local portal = "xdg-desktop-portal/tam-pane-portals.conf"
local pane = "tamlinux/session/tam-pane.lua"
local stock_portals = "[preferred]\ndefault=gtk\norg.freedesktop.impl.portal.ScreenCast=wlr\n"
    .. "org.freedesktop.impl.portal.Screenshot=wlr\norg.freedesktop.impl.portal.FileChooser=gtk\n"
    .. "org.freedesktop.impl.portal.Inhibit=none\n"
M.portal = portal
M.pane = pane
M.required = { pane }
M.stock_portals = stock_portals

local function in_tree(path, root)
    return path == root or path:sub(1, #root + 1) == root .. "/"
end

local function safe(path)
    local current = fs.dirname(path)
    while current ~= "/" do
        assert(not fs.is_link(current), "Redirected parent: " .. path)
        local parent = fs.dirname(current)
        if current == parent then break end
        current = parent
    end
end

local function snapshot(path)
    safe(path)
    local info, reason = fs.lstat(path)
    if not info and reason == fs.ENOENT then return { kind = "absent" } end
    assert(info and info.uid == tonumber(C.getuid()), "Owner mismatch: " .. path)
    if info.is_link then return { kind = "link", link = assert(fs.readlink(path)) } end
    assert(info.is_file and info.size <= limit, "Expected bounded regular file: " .. path)
    local fd = C.open(path, bit.bor(fs.O_RDONLY, fs.O_NOFOLLOW))
    assert(fd >= 0, path .. ": " .. fs.strerror())
    local ok, result = pcall(function()
        local current = ffi.new("struct stat[1]")
        assert(C.fstat(fd, current) == 0, fs.strerror())
        assert(tonumber(current[0].st_dev) == info.dev and tonumber(current[0].st_ino) == info.ino,
            "File changed while opening")
        local buffer = ffi.new("char[?]", limit + 1)
        local count = 0
        while count <= limit do
            local size = tonumber(C.read(fd, buffer + count, limit + 1 - count))
            if size == 0 then break end
            if size < 0 then
                assert(ffi.errno() == fs.EINTR, fs.strerror())
            else
                count = count + size
            end
        end
        assert(count <= limit, "File grew beyond limit")
        return { kind = "file", bytes = ffi.string(buffer, count), mode = info.perm }
    end)
    C.close(fd)
    if not ok then error(result, 0) end
    return result
end

local function read_record(path)
    local state = snapshot(path)
    if state.kind == "absent" then return nil end
    assert(state.kind == "file" and state.mode == files.private, "expected private settings record: " .. path)
    return json.decode(state.bytes)
end

local function publish_default(target, default)
    if fs.lexists(target) then return end
    safe(target)
    local parent = fs.dirname(target)
    assert(fs.makedirs(parent, private_directory))
    files.tempdir(parent, ".tamlinux-default-", function(temporary)
        local staged = fs.join(temporary, "default")
        local mode = bit.band(assert(fs.stat(default)).perm, standard_mode)
        local data = assert(fs.read_file(default))
        assert(#data <= limit, "Session bytes exceed limit")
        files.write(staged, mode, data)
        if C.link(staged, target) ~= 0 then assert(ffi.errno() == fs.EEXIST, fs.strerror()) end
        files.sync_dir(parent, true)
    end)
end

local function run_checked(argv, timeout)
    local result = proc.run(argv, { capture = true, timeout = timeout })
    assert(result.code == 0, (result.stderr ~= "" and result.stderr)
        or ("command failed (exit %d): %s"):format(result.code, argv[1]))
end

local function non_systemd_init(root)
    root = root or "/"
    local prefix = root == "/" and "/" or (root .. "/")
    if fs.is_dir(prefix .. "run/systemd/system") then return false end
    return fs.is_file(prefix .. "sbin/openrc")
        or fs.is_file(prefix .. "usr/bin/openrc")
        or fs.is_file(prefix .. "usr/bin/runit")
        or fs.is_dir(prefix .. "etc/runit")
end

local function default_dependencies(root)
    root = root or "/"
    return {
        reload_units = function()
            if non_systemd_init(root) then return end
            run_checked({ "/usr/bin/systemctl", "--user", "daemon-reload" }, 15)
        end,
        -- This helper is owned by the stem selected in the cultivar, and
        -- older stems retain their own interpreter and default-setting rules.
        apply_defaults = function(path)
            local handle = assert(io.open(path, "r"))
            local shebang = handle:read("*l")
            handle:close()
            if shebang == "#!/usr/bin/env lua" or shebang == "#!/usr/bin/env lua5.5"
                or shebang == "#!/usr/bin/lua" or shebang == "#!/usr/bin/lua5.5" then
                local lua = non_systemd_init(root) and "/usr/bin/lua5.5" or "/usr/bin/lua"
                run_checked({ lua, "-E", path })
            elseif shebang == "#!/usr/bin/env luajit" or shebang == "#!/usr/bin/luajit" then
                run_checked({ "/usr/bin/luajit", "-E", path })
            else
                run_checked({ path })
            end
        end,
    }
end

M.non_systemd_init = non_systemd_init
M.default_dependencies = default_dependencies

function M.new(environ, dependencies)
    local home = assert(environ.HOME, "HOME is required")
    local function location(variable, fallback)
        local configured = environ[variable]
        return configured and configured ~= "" and configured or fs.join(home, fallback)
    end
    local config = location("XDG_CONFIG_HOME", ".config")
    local state = fs.join(location("XDG_STATE_HOME", ".local/state"), "tamlinux/source-session")
    local data = location("XDG_DATA_HOME", ".local/share")
    local owner = fs.stat(home)
    assert(home:sub(1, 1) == "/" and fs.realpath(home) == home and owner and owner.uid == tonumber(C.geteuid())
        and config:sub(1, 1) == "/" and state:sub(1, 1) == "/" and data:sub(1, 1) == "/"
        and in_tree(config, home) and in_tree(state, home)
        and not (config .. "/"):find("/../", 1, true) and not (state .. "/"):find("/../", 1, true),
        "source session requires owned home and in-home XDG paths")
    local local_base = fs.join(home, ".local")
    for _, path in ipairs({ config, state }) do
        assert(not in_tree(path, local_base) or in_tree(path, fs.join(local_base, "state")),
            "source settings destination overlaps local software: " .. path)
    end
    return { home = home, config = config, state = state, dependencies = dependencies or default_dependencies() }
end

local function locked(state, callback)
    local lock = fs.join(state, "lock")
    safe(lock)
    assert(fs.makedirs(state, private_directory))
    local info = assert(fs.lstat(state))
    assert(info.is_dir and info.uid == tonumber(C.geteuid()) and bit.band(info.perm, tonumber("077", 8)) == 0,
        "expected private source session directory: " .. state)
    local flags = bit.bor(fs.O_CREAT, fs.O_RDWR, fs.O_NOFOLLOW)
    local fd = C.open(lock, flags, ffi.cast("mode_t", files.private))
    assert(fd >= 0, lock .. ": " .. fs.strerror())
    local ok, error_message = pcall(function()
        assert(C.flock(fd, bit.bor(fs.LOCK_EX, fs.LOCK_NB)) == 0, lock .. ": " .. fs.strerror())
        callback()
    end)
    C.close(fd)
    if not ok then error(error_message, 0) end
end

local function read_identity(active, pending)
    assert(not fs.lexists(pending), "source installation is incomplete; recover from the console")
    local digest = assert(files.read_json(active)).current
    assert(type(digest) == "string" and #digest == 64 and digest:match("^[a-f0-9]+$"), "no active source installation")
    return digest
end

function M.ready(settings, defaults, active, pending)
    local runtime, required = fs.dirname(fs.dirname(defaults)), M.required
    local config, source = settings.config, fs.join(defaults, ".config")
    locked(settings.state, function()
        local digest = read_identity(active, pending)
        local receipt_path = fs.join(settings.state, "ready.json")
        local receipt = read_record(receipt_path)
        if not receipt then
            local staged = fs.walk_files(source, { include_links = true })
            table.sort(staged, function(a, b) return a.rel < b.rel end)
            for _, entry in ipairs(staged) do
                if fs.is_file(entry.path) then
                    local destination = entry.rel:sub(1, 5) == "bash/" and fs.join(settings.home, ".config") or config
                    publish_default(fs.join(destination, entry.rel), entry.path)
                end
            end
            local state_parent = fs.dirname(settings.state)
            for _, path in ipairs({
                fs.join(settings.home, ".bashrc"), fs.join(settings.home, ".gnupg/dirmngr.conf"),
                fs.join(state_parent, "user-defaults/bashrc.original"),
                fs.join(state_parent, "user-defaults/dirmngr.json"),
            }) do safe(path) end
            settings.dependencies.apply_defaults(fs.join(runtime, "share/tamlinux/user-defaults/apply"))
        end
        for _, relative in ipairs(required) do
            local target = fs.join(config, relative)
            local from = fs.join(source, relative)
            if receipt and fs.is_file(from) then publish_default(target, from) end
            local value = snapshot(target)
            local bytes = value.kind == "file" and value.bytes or ""
            assert(bytes ~= "" and not bytes:find("/usr/lib/tamlinux/source/current/", 1, true)
                and not bytes:find("/nix/store/", 1, true),
                "source session setting is unavailable or references retired paths: " .. target)
        end
        do
            local target = fs.join(config, portal)
            local value = snapshot(target)
            if value.bytes == stock_portals then
                assert(fs.unlink(target))
            elseif value.kind == "file" then
                for line in value.bytes:gmatch("[^\n]+") do
                    if line:match("^[^#]*[=;]%s*wlr%s*;") or line:match("^[^#]*[=;]%s*wlr%s*$") then
                        io.stderr:write("Tamlinux: edited portal preferences still select wlr: ", target, "\n")
                        break
                    end
                end
            end
        end
        local record = { current = digest }
        local changed = not receipt or receipt.current ~= digest
            or next(receipt) ~= "current" or next(receipt, "current") ~= nil
        if changed then settings.dependencies.reload_units() end
        assert(not fs.lexists(pending) and (files.read_json(active) or {}).current == digest,
            "source installation changed while preparing the session")
        if changed then
            local bytes = json.encode(record, { indent = 2, sort_keys = true, ensure_ascii = true }) .. "\n"
            files.write(receipt_path, files.private, bytes)
        end
    end)
end

return M
