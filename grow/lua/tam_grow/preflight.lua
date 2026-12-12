-- Read pinned Arch prerequisites and inspect the target without changing it.
local bit = require("bit")
local ffi = require("ffi")
local fs = require("posix")
local json = require("json")
local proc = require("proc")
local M = {}

local build_commands = {
    { "ar", "binutils" },
    { "cc", "gcc" },
    { "file", "file" },
    { "git", "git" },
    { "luajit", "luajit" },
    { "make", "make" },
    { "pkg-config", "pkgconf" },
    -- Bridge: needed by tam-stem/tam-twig/tam-pane scripts; remove when ported (W40).
    { "python3", "python" },
    { "tic", "ncurses" },
    { "wayland-scanner", "wayland" },
}

local build_headers = {
    { "dbus-1", "dbus/dbus.h", "dbus" },
    { "libdrm", "drm_mode.h", "libdrm" },
    { "libdrm", "drm_fourcc.h", "libdrm" },
    { "libsystemd", "systemd/sd-device.h", "systemd-libs" },
    { "libpipewire-0.3", "pipewire/pipewire.h", "libpipewire" },
    { "libpng", "png.h", "libpng" },
    { "libcpuid", "libcpuid.h", "libcpuid" },
    { "libarchive", "archive.h", "libarchive" },
    { "ncursesw", "curses.h", "ncurses" },
    { "zlib", "zlib.h", "zlib" },
    { "egl", "EGL/egl.h", "libglvnd" },
    { "glesv2", "GLES2/gl2.h", "libglvnd" },
    { "gbm", "gbm.h", "mesa" },
    { "libinput", "libinput.h", "libinput" },
    { "wayland-client", "wayland-client-core.h", "wayland" },
    { "wayland-protocols", false, "wayland-protocols" },
    { "xkbcommon", "xkbcommon/xkbcommon.h", "libxkbcommon" },
    { "json-c", "json-c/json.h", "json-c" },
    { "gio-unix-2.0", "gio/gdesktopappinfo.h", "glib2" },
    { false, "magic.h", "file" },
}

local runtime_commands = {
    { "sh", "bash" },
    { "bash", "bash" },
    { "env", "coreutils" },
    -- Bridge: needed by tam-stem/tam-twig/tam-pane session scripts; remove when ported (W40).
    { "python3", "python>=3.12" },
    { "dbus-update-activation-environment", "dbus" },
    { "jq", "jq" },
    { "nft", "nftables" },
    { "mandb", "man-db" },
    { "systemctl", "systemd" },
    { "systemd-run", "systemd" },
    { "busctl", "systemd" },
    { "grim", "grim" },
    { "slurp", "slurp" },
    { "chromium", "chromium" },
}

local runtime_files = {
    { "usr/share/icons/Adwaita/cursors/left_ptr", "adwaita-cursors" },
    { "usr/share/fonts/TTF/JetBrainsMono-Regular.ttf", "ttf-jetbrains-mono" },
    { "usr/share/fonts/TTF/SymbolsNerdFontMono-Regular.ttf", "ttf-nerd-fonts-symbols-mono" },
    { "lib64/ld-linux-x86-64.so.2", "glibc" },
    { "usr/lib/libc.so.6", "glibc" },
    { "usr/lib/libm.so.6", "glibc" },
    { "usr/lib/libmagic.so.1", "file" },
    { "usr/lib/libcpuid.so.18", "libcpuid" },
    { "usr/lib/libdbus-1.so.3", "dbus" },
    { "usr/lib/libsystemd.so.0", "systemd-libs" },
    { "usr/lib/libz.so.1", "zlib" },
    { "usr/lib/libncursesw.so.6", "ncurses" },
    { "usr/lib/libEGL.so.1", "libglvnd" },
    { "usr/lib/libGLESv2.so.2", "libglvnd" },
    { "usr/lib/libgbm.so.1", "mesa" },
    { "usr/lib/libinput.so.10", "libinput" },
    { "usr/lib/libwayland-client.so.0", "wayland" },
    { "usr/lib/libxkbcommon.so.0", "libxkbcommon" },
    { "usr/lib/libjson-c.so.5", "json-c" },
    { "usr/lib/libgio-2.0.so.0", "glib2" },
    { "usr/lib/xdg-desktop-portal", "xdg-desktop-portal" },
    { "usr/lib/xdg-desktop-portal-gtk", "xdg-desktop-portal-gtk" },
    { "usr/lib/libpipewire-0.3.so.0", "libpipewire" },
    { "usr/lib/libpng16.so.16", "libpng" },
}

M.build_commands = build_commands
M.build_headers = build_headers
M.runtime_commands = runtime_commands
M.runtime_files = runtime_files

local legacy_headers = { unpack(build_headers) }
legacy_headers[#legacy_headers + 1] = { "wayland-server", "wayland-server-core.h", "wayland" }
legacy_headers[#legacy_headers + 1] = { "wlroots-0.20", "wlr/version.h", "wlroots0.20" }
local legacy_files = { unpack(runtime_files) }
legacy_files[#legacy_files + 1] = { "usr/lib/libwayland-server.so.0", "wayland" }
legacy_files[#legacy_files + 1] = { "usr/lib/libwlroots-0.20.so", "wlroots0.20" }

function M.stage_needs_wlroots(receipt)
    return (receipt.components or {})["tam-pane"] ~= nil and receipt.native_pane ~= true
end

local git_environment = { PATH = "/usr/bin:/bin", LC_ALL = "C.UTF-8", GIT_NO_LAZY_FETCH = "1" }
local pacman_environment = { PATH = "/usr/bin", LC_ALL = "C" }
local read_ok, exec_ok = 4, 1

local function trim(value)
    return (value:match("^%s*(.-)%s*$"))
end

local function lines(text)
    local position = 1
    return function()
        if position > #text then return nil end
        local newline = text:find("\n", position, true)
        local line = text:sub(position, newline and newline - 1 or #text)
        position = newline and newline + 1 or #text + 1
        return (line:gsub("\r$", ""))
    end
end

local function git_show(repo, ref, name)
    if not repo or not fs.exists(fs.join(repo, ".git")) then return nil end
    assert(not ref:find("%z"), "Invalid Git revision")
    local result = proc.run({ "/usr/bin/git", "-C", repo, "show", "--end-of-options", ref .. ":" .. name },
        { env = git_environment, capture = true })
    if result.code == 0 then return result.stdout end
end

local function contains(array, expected)
    for _, value in ipairs(array or {}) do
        if value == expected then return true end
    end
    return false
end

function M.cultivar_rootstock_problems(repo, ref, rootstock)
    ref, rootstock = ref or "HEAD", rootstock or "arch-systemd"
    local raw = git_show(repo, ref, "rootstocks.json")
    if raw == nil then return {} end
    local data = json.decode(raw)
    local problems = {}
    local stock = (data.rootstocks or {})[rootstock]
    if not stock then
        problems[#problems + 1] = ("rootstock '%s' is not declared in rootstocks.json"):format(rootstock)
    elseif stock.status ~= "supported" then
        problems[#problems + 1] = ("rootstock '%s' has status '%s' in rootstocks.json")
            :format(rootstock, stock.status or "unknown")
    end
    local cultivar = trim(git_show(repo, ref, "CULTIVAR") or "")
    if cultivar == "" then return problems end
    local entry = (data.cultivars or {})[cultivar]
    if not entry then
        problems[#problems + 1] = ("cultivar '%s' is not declared in rootstocks.json"):format(cultivar)
    elseif not contains(entry.rootstocks, rootstock) then
        problems[#problems + 1] = ("cultivar '%s' cannot grow on rootstock '%s' per rootstocks.json")
            :format(cultivar, rootstock)
    end
    return problems
end

function M.cultivar_dependencies(repo, ref, rootstock)
    ref, rootstock = ref or "HEAD", rootstock or "arch-systemd"
    local raw = git_show(repo, ref, "dependencies.json")
    if raw == nil then return nil end
    local order = {}
    local data = json.decode(raw, { object_order = order })
    local cultivar = trim(git_show(repo, ref, "CULTIVAR") or "")
    local entry = (data.cultivars or {})[cultivar]
    assert(entry, ("cultivar '%s' is not declared in dependencies.json"):format(cultivar))
    local stock = (entry.rootstocks or {})[rootstock]
    assert(stock, ("dependencies.json has no '%s' package list for cultivar '%s'"):format(rootstock, cultivar))
    local groups = stock.groups
    local packages, seen = {}, {}
    for _, name in ipairs(order[groups] or {}) do
        for _, package in ipairs(groups[name]) do
            assert(type(package) == "string" and not package:find("%z"), "Invalid declared package")
            if not seen[package] then
                seen[package] = true
                packages[#packages + 1] = package
            end
        end
    end
    return packages
end

function M.declared_packages(path)
    local packages = {}
    for raw in lines(assert(fs.read_file(path))) do
        local package = trim(raw:match("^[^#]*"))
        if package ~= "" then packages[#packages + 1] = package end
    end
    return packages
end

-- Keep deps, preflight and the fallback package list in step when the
-- cultivar and compositor are at different points in the transition.
function M.pane_packages(packages, legacy)
    local result = {}
    for _, spec in ipairs(packages) do
        if legacy or spec ~= "wlroots0.20" then result[#result + 1] = spec end
    end
    for _, spec in ipairs({ "libdrm", "libglvnd", "mesa", "libinput" }) do
        if not contains(result, spec) then result[#result + 1] = spec end
    end
    if legacy and not contains(result, "wlroots0.20") then result[#result + 1] = "wlroots0.20" end
    return result
end

local function pacman_query(root, arguments, missing)
    local db = fs.join(root, "var/lib/pacman")
    local local_db = db .. "/local"
    local version = local_db .. "/ALPM_DB_VERSION"
    assert(fs.is_dir(local_db) and fs.C.access(local_db, bit.bor(read_ok, exec_ok)) == 0
        and fs.is_file(version) and fs.C.access(version, read_ok) == 0,
        "cannot read the local Pacman database at " .. db)

    local argv = { "/usr/bin/pacman", "--config", "/dev/null", "--dbpath", db }
    for _, value in ipairs(arguments) do
        assert(type(value) == "string" and not value:find("%z"), "Invalid Pacman argument")
        argv[#argv + 1] = value
    end
    local result = proc.run(argv, { env = pacman_environment, capture = true })
    local output, valid_missing = {}, true
    for line in lines(result.stdout) do
        output[#output + 1] = line
        if not contains(missing, line) then valid_missing = false end
    end
    local valid = result.code == 0 or (result.code == 127 and #output > 0 and valid_missing)
    if not valid or result.stderr ~= "" then
        local detail = trim(result.stderr)
        if detail == "" then detail = "query exited with status " .. result.code end
        error("cannot query the local Pacman database at " .. db .. ": " .. detail, 0)
    end
    return output
end

function M.missing_pacman_packages(root, path, packages)
    local specs = packages or (path and fs.is_file(path) and M.declared_packages(path)) or {}
    if #specs == 0 then return {} end
    local arguments, missing = { "-T", "--" }, {}
    for _, spec in ipairs(specs) do arguments[#arguments + 1] = spec end
    for _, spec in ipairs(pacman_query(root, arguments, specs)) do
        local name = spec:gsub(">=.*$", ""):gsub("=.*$", "")
        missing[#missing + 1] = name
    end
    return missing
end

-- pkg-config quotes or backslash-escapes individual flags. Parse words
-- without expansion so its output stays data in the compiler's argv.
local function flag_words(text)
    local flags, buffer = {}, {}
    local quote, started = nil, false
    local i = 1
    while i <= #text do
        local char = text:sub(i, i)
        if char == quote then
            quote = nil
        elseif not quote and (char == "'" or char == '"') then
            quote, started = char, true
        elseif char == "\\" and quote ~= "'" then
            i = i + 1
            local next_char = text:sub(i, i)
            assert(next_char ~= "", "Invalid escape in pkg-config flags")
            if quote and next_char ~= quote and next_char ~= "\\" then
                buffer[#buffer + 1] = "\\"
            end
            buffer[#buffer + 1], started = next_char, true
        elseif not quote and char:match("[ \t\r\n]") then
            if started then flags[#flags + 1] = table.concat(buffer) end
            buffer, started = {}, false
        else
            buffer[#buffer + 1], started = char, true
        end
        i = i + 1
    end
    assert(not quote, "Invalid quote in pkg-config flags")
    if started then flags[#flags + 1] = table.concat(buffer) end
    return flags
end

local function which(name, path)
    for directory in (path .. ":"):gmatch("([^:]*):") do
        local candidate = fs.join(directory, name)
        if fs.is_file(candidate) and fs.C.access(candidate, exec_ok) == 0 then return candidate end
    end
end

function M.build_problems(env, legacy)
    local tools, problems = {}, {}
    for _, entry in ipairs(build_commands) do
        local name, package = unpack(entry)
        tools[name] = which(name, env.PATH)
        if not tools[name] then
            problems[#problems + 1] = ("%s (Arch package: %s)"):format(name, package)
        end
    end
    for _, entry in ipairs(legacy and legacy_headers or build_headers) do
        local module, header, package = unpack(entry)
        local flags
        if not module then
            flags = {}
        elseif tools["pkg-config"] then
            local probe = proc.run({ tools["pkg-config"], "--cflags", module }, { env = env, capture = true })
            if probe.code ~= 0 then
                problems[#problems + 1] = ("pkg-config:%s (Arch package: %s)"):format(module, package)
            else
                flags = flag_words(probe.stdout)
            end
        end
        if flags and header and tools.cc then
            local argv = { tools.cc }
            for _, flag in ipairs(flags) do argv[#argv + 1] = flag end
            for _, flag in ipairs({ "-fsyntax-only", "-x", "c", "-" }) do argv[#argv + 1] = flag end
            local probe = proc.run(argv, { env = env, capture = true, stdin = "#include <" .. header .. ">\n" })
            if probe.code ~= 0 then
                problems[#problems + 1] = ("header %s (Arch package: %s)"):format(header, package)
            end
        end
    end
    return problems
end

function M.native_file(root, path, mode)
    local resolved = fs.realpath(fs.join(root, path))
    local prefix = fs.join(root, "usr") .. "/"
    return resolved ~= nil and resolved:sub(1, #prefix) == prefix
        and fs.is_file(resolved) and fs.C.access(resolved, mode) == 0
end

function M.runtime_problems(root, legacy)
    local is_arch = false
    if ffi.arch == "x64" and M.native_file(root, "usr/lib/os-release", read_ok) then
        for line in lines(assert(fs.read_file(fs.join(root, "usr/lib/os-release")))) do
            if line == "ID=arch" or line == 'ID="arch"' then is_arch = true end
        end
    end
    if not is_arch then return { "runtime preflight requires x86_64 Arch Linux with systemd" } end

    local requirements, seen, problems = {}, {}, {}
    local required_files = legacy and legacy_files or runtime_files
    for _, group in ipairs({ runtime_commands, required_files }) do
        for _, entry in ipairs(group) do
            local package = entry[2]
            if not seen[package] then
                seen[package] = true
                requirements[#requirements + 1] = package
            end
        end
    end
    table.sort(requirements)
    local arguments = { "-T", "--" }
    for _, package in ipairs(requirements) do arguments[#arguments + 1] = package end
    for _, package in ipairs(pacman_query(root, arguments, requirements)) do
        problems[#problems + 1] = "missing Arch package dependency: " .. package
    end
    for _, entry in ipairs(runtime_commands) do
        local name, package = unpack(entry)
        if not M.native_file(root, "usr/bin/" .. name, exec_ok) then
            problems[#problems + 1] = ("missing native executable /usr/bin/%s (Arch package: %s)"):format(name, package)
        end
    end
    for _, entry in ipairs(required_files) do
        local path, package = unpack(entry)
        if not M.native_file(root, path, read_ok) then
            problems[#problems + 1] = ("missing native file /%s (Arch package: %s)"):format(path, package)
        end
    end
    return problems
end

function M.destination_owners(root, destinations)
    local paths, owners = {}, {}
    for _, path in ipairs(destinations) do paths["/" .. path] = true end
    for _, line in ipairs(pacman_query(root, { "-Ql" })) do
        local package, path = line:match("^([^ ]*) (/.*)$")
        assert(package and path, "unexpected Pacman file listing: " .. line)
        if paths[(path:gsub("/+$", ""))] then
            local name = path:gsub("^/+", ""):gsub("/+$", "")
            local packages = owners[name] or {}
            packages[package] = true
            owners[name] = packages
        end
    end
    return owners
end

function M.ownership_problems(root, destinations)
    local problems = {}
    for path, packages in pairs(M.destination_owners(root, destinations)) do
        for package in pairs(packages) do
            problems[#problems + 1] = ("source destination /%s is owned by Arch package %s"):format(path, package)
        end
    end
    table.sort(problems)
    return problems
end

return M
