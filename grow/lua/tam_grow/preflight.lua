-- Read pinned rootstock prerequisites and inspect the target without changing it.
local bit = require("bit")
local ffi = require("ffi")
local fs = require("tam.posix")
local json = require("tam.json")
local proc = require("tam.proc")
local M = {}

local build_commands = {
    { "ar", "binutils" },
    { "cc", "gcc" },
    { "file", "file" },
    { "git", "git" },
    { "lua", "lua" },
    { "make", "make" },
    { "pkg-config", "pkgconf" },
    { "tic", "ncurses" },
    { "wayland-scanner", "wayland" },
}

local build_headers = {
    { "dbus-1", "dbus/dbus.h", "dbus" },
    { "libsystemd", "systemd/sd-device.h", "systemd-libs" },
    { "libpipewire-0.3", "pipewire/pipewire.h", "libpipewire" },
    { "libpng", "png.h", "libpng" },
    { "ncursesw", "curses.h", "ncurses" },
    { "zlib", "zlib.h", "zlib" },
    { "egl", "EGL/egl.h", "libglvnd" },
    { "glesv2", "GLES2/gl2.h", "libglvnd" },
    { "gbm", "gbm.h", "mesa" },
    { "libinput", "libinput.h", "libinput" },
    { "wayland-client", "wayland-client-core.h", "wayland" },
    { "gio-unix-2.0", "gio/gdesktopappinfo.h", "glib2" },
    { false, "magic.h", "file" },
}

local runtime_commands = {
    { "sh", "bash" },
    { "bash", "bash" },
    { "env", "coreutils" },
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
    { "usr/lib/libdbus-1.so.3", "dbus" },
    { "usr/lib/libsystemd.so.0", "systemd-libs" },
    { "usr/lib/libz.so.1", "zlib" },
    { "usr/lib/libncursesw.so.6", "ncurses" },
    { "usr/lib/libEGL.so.1", "libglvnd" },
    { "usr/lib/libGLESv2.so.2", "libglvnd" },
    { "usr/lib/libgbm.so.1", "mesa" },
    { "usr/lib/libinput.so.10", "libinput" },
    { "usr/lib/libwayland-client.so.0", "wayland" },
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

-- Require native compositor libraries even with a minimal package list.
function M.pane_packages(packages)
    local result = {}
    for _, spec in ipairs(packages) do
        if spec ~= "wlroots0.20" then result[#result + 1] = spec end
    end
    for _, spec in ipairs({ "libglvnd", "mesa", "libinput" }) do
        if not contains(result, spec) then result[#result + 1] = spec end
    end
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

-- The signed-input Chromium recipe supplies this marker and the portal policy.
function M.native_browser(root)
    return fs.read_file(fs.join(root, "usr/share/chromium-tamlinux/profile")) == "native\n"
end

local function browser_packages(root, specs)
    if not M.native_browser(root) then return specs end
    local result = {}
    for _, spec in ipairs(specs) do
        if spec ~= "xdg-desktop-portal-gtk" then
            result[#result + 1] = spec == "chromium" and "chromium-tamlinux" or spec
        end
    end
    return result
end

function M.missing_pacman_packages(root, path, packages)
    local specs = packages or (path and fs.is_file(path) and M.declared_packages(path)) or {}
    specs = browser_packages(root, specs)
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

local alpine_packages = {
    lua = "lua5.5", dbus = "dbus-dev", ["systemd-libs"] = "elogind-dev",
    libpipewire = "pipewire-dev", libpng = "libpng-dev", ncurses = "ncurses-dev",
    zlib = "zlib-dev", libglvnd = "mesa-dev", mesa = "mesa-dev",
    libinput = "libinput-dev", wayland = "wayland-dev", glib2 = "glib-dev", file = "file-dev",
}

local void_packages = {
    lua = "lua55", diffutils = "diffutils",
    dbus = "dbus-devel", ["systemd-libs"] = "elogind-devel",
    libpipewire = "pipewire-devel", libpng = "libpng-devel", ncurses = "ncurses-devel",
    zlib = "zlib-devel", libglvnd = "libglvnd-devel", mesa = "libgbm-devel",
    libinput = "libinput-devel", wayland = "wayland-devel", glib2 = "glib-devel", file = "file-devel",
}

local gentoo_packages = {
    binutils = "sys-devel/binutils", gcc = "sys-devel/gcc", make = "dev-build/make",
    file = "sys-apps/file", git = "dev-vcs/git", lua = "dev-lang/tamlinux-lua",
    pkgconf = "virtual/pkgconfig", ncurses = "sys-libs/ncurses",
    wayland = "dev-libs/wayland", diffutils = "sys-apps/diffutils",
    dbus = "sys-apps/dbus", ["systemd-libs"] = "sys-auth/elogind",
    libpipewire = "media-video/pipewire", libpng = "media-libs/libpng",
    zlib = "sys-libs/zlib", libglvnd = "media-libs/libglvnd", mesa = "media-libs/mesa",
    libinput = "dev-libs/libinput", glib2 = "dev-libs/glib",
}

local session_probe = [[
#include <systemd/sd-bus.h>
#include <systemd/sd-login.h>
#include <systemd/sd-device.h>
int main(void) {
    sd_bus *bus = 0;
    sd_device *dev = 0;
    char *session = 0;
    return sd_bus_open_system(&bus) + sd_pid_get_session(0, &session)
        + sd_device_new_from_devnum(&dev, 'c', 0);
}
]]

function M.build_problems(env, rootstock)
    local alpine = rootstock == "alpine-openrc"
    local void = rootstock == "void-runit"
    local gentoo = rootstock == "gentoo-openrc"
    local function hint(item, package)
        if alpine then return item .. " (apk package: " .. (alpine_packages[package] or package) .. ")" end
        if void then return item .. " (xbps package: " .. (void_packages[package] or package) .. ")" end
        if gentoo then return item .. " (Portage package: " .. (gentoo_packages[package] or package) .. ")" end
        return item .. " (Arch package: " .. package .. ")"
    end
    local tools, problems = {}, {}
    for _, entry in ipairs(build_commands) do
        local name, package = table.unpack(entry)
        if (alpine or void or gentoo) and name == "lua" then name = "lua5.5" end
        tools[name] = which(name, env.PATH)
        if not tools[name] then
            problems[#problems + 1] = hint(name, package)
        end
    end
    if void or gentoo then
        tools.cmp = which("cmp", env.PATH)
        if not tools.cmp then
            problems[#problems + 1] = hint("cmp", "diffutils")
        end
    end
    for _, entry in ipairs(build_headers) do
        local module, header, package = table.unpack(entry)
        local flags
        if not module then
            flags = {}
        elseif tools["pkg-config"] then
            local probe = proc.run({ tools["pkg-config"], "--cflags", module }, { env = env, capture = true })
            if probe.code ~= 0 and gentoo and module == "libsystemd" then
                probe = proc.run({ tools["pkg-config"], "--cflags", "libelogind" }, { env = env, capture = true })
            end
            if probe.code ~= 0 then
                problems[#problems + 1] = hint("pkg-config:" .. module, package)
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
                problems[#problems + 1] = hint("header " .. header, package)
            end
        end
    end
    if (alpine or void or gentoo) and tools.cc and tools["pkg-config"] then
        local flags = proc.run({ tools["pkg-config"], "--cflags", "--libs", "libsystemd" },
            { env = env, capture = true })
        if flags.code ~= 0 and gentoo then
            flags = proc.run({ tools["pkg-config"], "--cflags", "--libs", "libelogind" },
                { env = env, capture = true })
        end
        if flags.code == 0 then
            local link = proc.run({ tools.cc, "-x", "c", "-", "-o", "/dev/null",
                table.unpack(flag_words(flags.stdout)) }, { env = env, capture = true, stdin = session_probe })
            if link.code ~= 0 then
                problems[#problems + 1] = hint("cannot link sd-bus, sd-login and sd-device", "systemd-libs")
            end
        end
    end
    return problems
end

-- A package file under /usr, or a settings file under /etc.
function M.native_file(root, path, mode)
    local resolved = fs.realpath(fs.join(root, path))
    local prefix = fs.join(root, path:match("^etc/") and "etc" or "usr") .. "/"
    return resolved ~= nil and resolved:sub(1, #prefix) == prefix
        and fs.is_file(resolved) and fs.C.access(resolved, mode) == 0
end

function M.detect_container(root, env)
    root = root or "/"
    if fs.exists(fs.join(root, "run/.containerenv")) then
        return "podman"
    end
    if fs.exists(fs.join(root, ".dockerenv")) then
        return "docker"
    end
    local val = env and env.container or os.getenv("container")
    if val and val ~= "" then
        return val
    end
    return nil
end

function M.detect_rootstock(root)
    if ffi.arch ~= "x64" or not M.native_file(root, "usr/lib/os-release", read_ok) then
        return nil
    end
    for line in lines(assert(fs.read_file(fs.join(root, "usr/lib/os-release")))) do
        if line == "ID=arch" or line == 'ID="arch"' then return "arch-systemd" end
        if line == "ID=alpine" or line == 'ID="alpine"' then return "alpine-openrc" end
        if line == "ID=void" or line == 'ID="void"' then return "void-runit" end
        if line == "ID=gentoo" or line == 'ID="gentoo"' or line == "ID='gentoo'" then return "gentoo-openrc" end
    end
end

M.void_pending = "Void runit: this Grow action is not ready for Void."
M.void_runtime_problem = "Void Linux detected. Guided Grow still requires the XBPS and runit backends for void-runit."
M.gentoo_pending = "Gentoo OpenRC: this Grow action is not ready for Gentoo."
M.gentoo_runtime_problem = "Gentoo Linux detected. Guided Grow still requires the Portage and OpenRC backends for gentoo-openrc."

local xml_entities = { lt = "<", gt = ">", amp = "&", quot = '"', apos = "'" }

local function unescape_xml(text, source)
    return (text:gsub("&([^;]+);", function(entity)
        local named = xml_entities[entity]
        if named then return named end
        local hex = entity:match("^#x([%da-fA-F]+)$")
        if hex then return utf8.char(tonumber(hex, 16)) end
        local dec = entity:match("^#(%d+)$")
        if dec then return utf8.char(tonumber(dec, 10)) end
        error("malformed XML entity in " .. source .. ": &" .. entity .. ";", 0)
    end))
end

local function parse_plist(text, source)
    if type(text) ~= "string" or text == "" then
        error("malformed XBPS plist " .. source .. ": empty file", 0)
    end
    local pos, len = 1, #text
    local dict_mt, array_mt = {}, {}

    local function fail(detail)
        error("malformed XBPS plist " .. source .. ": " .. detail, 0)
    end

    local function skip_ws_and_misc()
        while pos <= len do
            local _, ws_end = text:find("^[ \t\r\n]+", pos)
            if ws_end then
                pos = ws_end + 1
            elseif text:sub(pos, pos + 3) == "<!--" then
                local close = text:find("-->", pos + 4, true)
                if not close then fail("unterminated XML comment") end
                pos = close + 3
            elseif text:sub(pos, pos + 1) == "<?" then
                local close = text:find("?>", pos + 2, true)
                if not close then fail("unterminated XML processing instruction") end
                pos = close + 2
            elseif text:sub(pos, pos + 8) == "<!DOCTYPE" then
                local close = text:find(">", pos + 9, true)
                if not close then fail("unterminated DOCTYPE") end
                pos = close + 1
            else
                break
            end
        end
    end

    local function read_tag()
        skip_ws_and_misc()
        if pos > len then fail("unexpected end of file") end
        if text:sub(pos, pos) ~= "<" then fail("expected XML tag") end
        local gt = text:find(">", pos + 1, true)
        if not gt then fail("unterminated XML tag") end
        local raw = text:sub(pos + 1, gt - 1)
        pos = gt + 1
        local closing = raw:sub(1, 1) == "/"
        local self_closing = not closing and raw:sub(-1) == "/"
        local body = raw
        if closing then body = body:sub(2) end
        if self_closing then body = body:sub(1, -2) end
        local name = body:match("^([%a_][%w_%-]*)")
        if not name then fail("invalid XML tag <" .. raw .. ">") end
        return name, closing, self_closing
    end

    local function read_text_until(expected)
        local close_tag = "</" .. expected .. ">"
        local stop = text:find(close_tag, pos, true)
        if not stop then fail("missing closing tag " .. close_tag) end
        local raw = text:sub(pos, stop - 1)
        if raw:find("<", 1, true) then fail("unexpected nested tag inside <" .. expected .. ">") end
        pos = stop + #close_tag
        return unescape_xml(raw, source)
    end

    local parse_value

    local function parse_dict()
        local out = setmetatable({}, dict_mt)
        local seen = {}
        while true do
            local name, closing, self_closing = read_tag()
            if closing then
                if name ~= "dict" then fail("unexpected closing tag </" .. name .. "> inside <dict>") end
                return out
            end
            if name ~= "key" then fail("expected <key> inside <dict>, got <" .. name .. ">") end
            local key = self_closing and "" or read_text_until("key")
            if seen[key] then fail("duplicate key '" .. key .. "' in <dict>") end
            seen[key] = true
            local val_tag, val_closing, val_self = read_tag()
            if val_closing then fail("missing value for key '" .. key .. "' in <dict>") end
            out[key] = parse_value(val_tag, val_self)
        end
    end

    local function parse_array()
        local out = setmetatable({}, array_mt)
        while true do
            local name, closing, self_closing = read_tag()
            if closing then
                if name ~= "array" then fail("unexpected closing tag </" .. name .. "> inside <array>") end
                return out
            end
            out[#out + 1] = parse_value(name, self_closing)
        end
    end

    parse_value = function(name, self_closing)
        if name == "dict" then
            return self_closing and setmetatable({}, dict_mt) or parse_dict()
        elseif name == "array" then
            return self_closing and setmetatable({}, array_mt) or parse_array()
        elseif name == "string" or name == "date" or name == "data" then
            return self_closing and "" or read_text_until(name)
        elseif name == "integer" or name == "real" then
            if self_closing then fail("empty <" .. name .. "/> value") end
            local raw = trim(read_text_until(name))
            local num = tonumber(raw)
            if not num then fail("invalid <" .. name .. "> value: " .. raw) end
            return num
        elseif name == "true" then
            if not self_closing then fail("<true> must be self-closing") end
            return true
        elseif name == "false" then
            if not self_closing then fail("<false> must be self-closing") end
            return false
        else
            fail("unsupported plist tag <" .. name .. ">")
        end
    end

    local root_tag, root_closing, root_self = read_tag()
    if root_closing or root_self or root_tag ~= "plist" then
        fail("expected <plist> root element")
    end
    local val_tag, val_closing, val_self = read_tag()
    if val_closing then fail("empty <plist> element") end
    local value = parse_value(val_tag, val_self)
    local end_tag, end_closing = read_tag()
    if not end_closing or end_tag ~= "plist" then fail("expected </plist>") end
    skip_ws_and_misc()
    if pos <= len then fail("unexpected trailing data after </plist>") end
    return value, dict_mt, array_mt
end

local function normalize_xbps_path(raw, source)
    if type(raw) ~= "string" or raw:sub(1, 1) ~= "/" then
        error("malformed XBPS path in " .. source, 0)
    end
    local rel = raw:gsub("/+", "/"):gsub("^/+", ""):gsub("/+$", "")
    return rel ~= "" and rel or nil
end

local function require_target_dir(root_real, root_prefix, parts, db_dir, err_prefix)
    local current = root_real
    for _, part in ipairs(parts) do
        current = fs.join(current, part)
        local linfo = fs.lstat(current)
        if not linfo then
            error(err_prefix .. db_dir, 0)
        end
        if linfo.is_link or not linfo.is_dir then
            error(err_prefix .. db_dir
                .. ": unsafe symlink or non-directory " .. current, 0)
        end
        local resolved = fs.realpath(current)
        if not resolved or resolved:sub(1, #root_prefix) ~= root_prefix then
            error(err_prefix .. db_dir
                .. ": path resolves outside target root " .. current, 0)
        end
    end
    if fs.C.access(current, bit.bor(read_ok, exec_ok)) ~= 0 then
        error(err_prefix .. db_dir, 0)
    end
    return current
end

local function read_target_file(root_prefix, path, err_prefix)
    local linfo = fs.lstat(path)
    if not linfo then return nil, "missing" end
    if linfo.is_link or not linfo.is_file then
        error(err_prefix .. ": unsafe symlink or non-regular file " .. path, 0)
    end
    local resolved = fs.realpath(path)
    if not resolved or resolved:sub(1, #root_prefix) ~= root_prefix then
        error(err_prefix .. ": path resolves outside target root " .. path, 0)
    end
    if fs.C.access(resolved, read_ok) ~= 0 then
        error(err_prefix, 0)
    end
    local fd = fs.C.open(path, bit.bor(fs.O_RDONLY, fs.O_NOFOLLOW, fs.O_CLOEXEC))
    if fd < 0 then
        error(err_prefix, 0)
    end
    local chunks = {}
    local buf = ffi.new("char[65536]")
    local ok, err = pcall(function()
        while true do
            local n = tonumber(fs.C.read(fd, buf, 65536))
            if n < 0 then
                if ffi.errno() ~= fs.EINTR then error(fs.strerror(), 0) end
            elseif n == 0 then
                break
            else
                chunks[#chunks + 1] = ffi.string(buf, n)
            end
        end
    end)
    fs.C.close(fd)
    if not ok then
        error(err_prefix .. ": " .. tostring(err), 0)
    end
    return table.concat(chunks)
end

-- Read XBPS's installed package database and file/alternative ownership for
-- the target root without invoking host xbps-query.
local function xbps_database(root, wanted)
    local db_dir = fs.join(root, "var/db/xbps")
    local root_real = fs.realpath(root)
    if not root_real or not fs.is_dir(root_real) then
        error("cannot read the local XBPS database at " .. db_dir, 0)
    end
    local root_prefix = root_real == "/" and "/" or (root_real .. "/")
    local safe_db_dir = require_target_dir(root_real, root_prefix, { "var", "db", "xbps" }, db_dir,
        "cannot read the local XBPS database at ")
    local pkgdb_path = fs.join(safe_db_dir, "pkgdb-0.38.plist")
    local raw_pkgdb = read_target_file(root_prefix, pkgdb_path,
        "cannot read the local XBPS database at " .. db_dir)
    if raw_pkgdb == nil then
        error("cannot read the local XBPS database at " .. db_dir, 0)
    end
    local db, dict_mt, array_mt = parse_plist(raw_pkgdb, pkgdb_path)
    if getmetatable(db) ~= dict_mt then
        error("malformed XBPS plist " .. pkgdb_path .. ": top-level element must be <dict>", 0)
    end

    local alternatives_index = db._XBPS_ALTERNATIVES_
    if alternatives_index ~= nil then
        if getmetatable(alternatives_index) ~= dict_mt then
            error("malformed XBPS plist " .. pkgdb_path .. ": _XBPS_ALTERNATIVES_ must be <dict>", 0)
        end
        for group, providers in pairs(alternatives_index) do
            if getmetatable(providers) ~= array_mt then
                error("malformed XBPS plist " .. pkgdb_path .. ": alternative group '" .. tostring(group) .. "' must be <array>", 0)
            end
            for _, provider in ipairs(providers) do
                if type(provider) ~= "string" or provider == "" then
                    error("malformed XBPS plist " .. pkgdb_path .. ": invalid alternative provider in group '" .. tostring(group) .. "'", 0)
                end
            end
        end
    end

    local installed, owners = {}, {}
    for pkg_key, entry in pairs(db) do
        if pkg_key ~= "_XBPS_ALTERNATIVES_" then
            if type(pkg_key) ~= "string" or not pkg_key:match("^[%w][%w+._-]*$") or getmetatable(entry) ~= dict_mt then
                error("malformed XBPS plist " .. pkgdb_path .. ": invalid package entry for " .. tostring(pkg_key), 0)
            end
            if type(entry.state) ~= "string" or entry.state == "" then
                error("malformed XBPS plist " .. pkgdb_path .. ": missing state for package " .. pkg_key, 0)
            end
            if entry.pkgname ~= nil and (type(entry.pkgname) ~= "string" or entry.pkgname ~= pkg_key) then
                error("malformed XBPS plist " .. pkgdb_path .. ": mismatched pkgname for package " .. pkg_key, 0)
            end
            if entry.installed_size ~= nil and (type(entry.installed_size) ~= "number"
                or entry.installed_size < 0 or math.floor(entry.installed_size) ~= entry.installed_size) then
                error("malformed XBPS plist " .. pkgdb_path .. ": invalid installed_size for package " .. pkg_key, 0)
            end
            if entry["metafile-sha256"] ~= nil and (type(entry["metafile-sha256"]) ~= "string"
                or entry["metafile-sha256"] == "") then
                error("malformed XBPS plist " .. pkgdb_path .. ": invalid metafile-sha256 for package " .. pkg_key, 0)
            end
            if entry.conf_files ~= nil and getmetatable(entry.conf_files) ~= array_mt then
                error("malformed XBPS plist " .. pkgdb_path .. ": conf_files must be <array> for package " .. pkg_key, 0)
            end
            if entry.state == "installed" then
                installed[pkg_key] = entry
            end
        end
    end

    if wanted then
        local function record_owner(rel, pkg)
            if rel and wanted[rel] then
                owners[rel] = owners[rel] or {}
                owners[rel][pkg] = true
            end
        end

        for pkg, entry in pairs(installed) do
            local files_path = fs.join(safe_db_dir, "." .. pkg .. "-files.plist")
            local raw_files = read_target_file(root_prefix, files_path,
                "cannot read XBPS file list " .. files_path)
            if raw_files ~= nil then
                local flist, fdict_mt, farray_mt = parse_plist(raw_files, files_path)
                if getmetatable(flist) ~= fdict_mt then
                    error("malformed XBPS plist " .. files_path .. ": top-level element must be <dict>", 0)
                end
                for _, section in ipairs({ "files", "conf_files", "links" }) do
                    local items = flist[section]
                    if items ~= nil then
                        if getmetatable(items) ~= farray_mt then
                            error("malformed XBPS plist " .. files_path .. ": " .. section .. " must be <array>", 0)
                        end
                        for _, item in ipairs(items) do
                            if getmetatable(item) ~= fdict_mt then
                                error("malformed XBPS plist " .. files_path .. ": invalid entry in " .. section, 0)
                            end
                            record_owner(normalize_xbps_path(item.file, files_path), pkg)
                        end
                    end
                end
            else
                local is_metapackage = entry.installed_size == 0
                    and entry["metafile-sha256"] == nil
                    and (entry.conf_files == nil or #entry.conf_files == 0)
                if not is_metapackage then
                    error("missing required XBPS file list " .. files_path .. " for installed package " .. pkg, 0)
                end
            end

            if entry.alternatives ~= nil then
                if getmetatable(entry.alternatives) ~= dict_mt then
                    error("malformed XBPS plist " .. pkgdb_path .. ": alternatives for " .. pkg .. " must be <dict>", 0)
                end
                for group, specs in pairs(entry.alternatives) do
                    if getmetatable(specs) ~= array_mt then
                        error("malformed XBPS plist " .. pkgdb_path .. ": alternatives group '" .. tostring(group) .. "' for " .. pkg .. " must be <array>", 0)
                    end
                    local active = alternatives_index and alternatives_index[group] and alternatives_index[group][1]
                    if not active or active == pkg then
                        for _, spec in ipairs(specs) do
                            if type(spec) ~= "string" then
                                error("malformed XBPS plist " .. pkgdb_path .. ": invalid alternative spec for " .. pkg, 0)
                            end
                            local link_part, target_part = spec:match("^([^:]+):(.+)$")
                            if not link_part or not target_part or target_part:sub(1, 1) ~= "/" then
                                error("malformed XBPS plist " .. pkgdb_path .. ": invalid alternative entry '" .. spec .. "' for " .. pkg, 0)
                            end
                            local full = link_part:sub(1, 1) == "/" and link_part
                                or (fs.dirname(target_part) .. "/" .. link_part)
                            record_owner(normalize_xbps_path(full, pkgdb_path), pkg)
                        end
                    end
                end
            end
        end
    end

    return installed, owners
end

function M.missing_xbps_packages(root, packages)
    local installed = xbps_database(root)
    local missing = {}
    for _, name in ipairs(packages) do
        assert(type(name) == "string" and name:match("^[%w][%w+._-]*$"), "invalid xbps package name")
        if not installed[name] then missing[#missing + 1] = name end
    end
    return missing
end

-- Extract PN from a Gentoo PMS PF directory name (PN-PV[-PR]).
-- Returns nil when PF does not match a valid versioned package name.
local function portage_pn(pf)
    local base = pf:gsub("%-r%d+$", "")
    local pn, ver = base:match("^(.+)%-(%d[%.%d]*%a?[_%a%d]*)$")
    if not pn or not pn:match("^[%w_][%w+._-]*$") then return nil end
    local tail = ver:match("^%d[%.%d]*%a?(.*)$")
    if tail and tail ~= "" then
        local pos = 1
        while pos <= #tail do
            local _, next_pos = tail:find("^_[%a]+%d*", pos)
            if not next_pos then return nil end
            local tag = tail:sub(pos + 1, next_pos):match("^(%a+)")
            if tag ~= "alpha" and tag ~= "beta" and tag ~= "pre" and tag ~= "rc" and tag ~= "p" then
                return nil
            end
            pos = next_pos + 1
        end
    end
    return pn
end

local function normalize_portage_path(raw, source)
    if type(raw) ~= "string" or raw:sub(1, 1) ~= "/" or raw:find("%z") then
        error("malformed Portage path in " .. source, 0)
    end
    local rel = raw:gsub("/+", "/"):gsub("^/+", ""):gsub("/+$", "")
    if rel == "" then return nil end
    local wrapped = "/" .. rel .. "/"
    if wrapped:find("/../", 1, true) or wrapped:find("/./", 1, true) then
        error("escaping Portage path in " .. source .. ": " .. raw, 0)
    end
    return rel
end

local function merged_usr_alias(root_real, root_prefix, rel)
    local top, rest = rel:match("^([^/]+)/(.+)$")
    if top ~= "bin" and top ~= "sbin" then return nil end
    local link = fs.join(root_real, top)
    local linfo = fs.lstat(link)
    if not linfo or not linfo.is_link then return nil end
    local target = fs.readlink(link)
    if target == "usr/bin" or target == "/usr/bin" then
        return "usr/bin/" .. rest
    end
    local resolved = fs.realpath(link)
    if resolved == fs.join(root_real, "usr/bin") and resolved:sub(1, #root_prefix) == root_prefix then
        return "usr/bin/" .. rest
    end
    return nil
end

local function parse_portage_contents(text, source, record_owner)
    for line in lines(text) do
        if line ~= "" then
            local kind = line:sub(1, 4)
            if kind == "dir " then
                normalize_portage_path(line:sub(5), source)
            elseif kind == "obj " then
                local path, hash, mtime = line:match("^obj (.+) (%x+) (%d+)$")
                if not path or #hash < 32 or not mtime then
                    error("malformed Portage CONTENTS " .. source .. ": " .. line, 0)
                end
                record_owner(normalize_portage_path(path, source))
            elseif kind == "sym " then
                local path, target, mtime = line:match("^sym (.+) %-> (.+) (%d+)$")
                if not path or not target or #target == 0 or not mtime then
                    error("malformed Portage CONTENTS " .. source .. ": " .. line, 0)
                end
                record_owner(normalize_portage_path(path, source))
            elseif kind == "fif " or kind == "dev " then
                local path, mtime = line:match("^[fd][ie][fv] (.+) (%d+)$")
                if not path or not mtime then
                    error("malformed Portage CONTENTS " .. source .. ": " .. line, 0)
                end
                record_owner(normalize_portage_path(path, source))
            else
                error("malformed Portage CONTENTS " .. source .. ": " .. line, 0)
            end
        end
    end
end

-- Read Portage's installed VDB (/var/db/pkg/<cat>/<pf>/CONTENTS) for the
-- target root without invoking host emerge, qfile, or equery.
local function portage_database(root, wanted)
    local db_dir = fs.join(root, "var/db/pkg")
    local err_prefix = "cannot read the local Portage database at "
    local root_real = fs.realpath(root)
    if not root_real or not fs.is_dir(root_real) then
        error(err_prefix .. db_dir, 0)
    end
    local root_prefix = root_real == "/" and "/" or (root_real .. "/")
    local safe_db_dir = require_target_dir(root_real, root_prefix, { "var", "db", "pkg" }, db_dir, err_prefix)

    local installed, owners = {}, {}
    local categories = fs.listdir(safe_db_dir)
    if not categories then
        error(err_prefix .. db_dir, 0)
    end
    table.sort(categories)

    for _, category in ipairs(categories) do
        if not category:match("^[%w_][%w+._-]*$") then
            error(err_prefix .. db_dir .. ": invalid category entry " .. tostring(category), 0)
        end
        local cat_dir = fs.join(safe_db_dir, category)
        local cat_linfo = fs.lstat(cat_dir)
        if not cat_linfo or cat_linfo.is_link or not cat_linfo.is_dir then
            error(err_prefix .. db_dir .. ": unsafe symlink or non-directory " .. cat_dir, 0)
        end
        local cat_resolved = fs.realpath(cat_dir)
        if not cat_resolved or cat_resolved:sub(1, #root_prefix) ~= root_prefix then
            error(err_prefix .. db_dir .. ": path resolves outside target root " .. cat_dir, 0)
        end
        if fs.C.access(cat_resolved, bit.bor(read_ok, exec_ok)) ~= 0 then
            error(err_prefix .. cat_dir, 0)
        end

        local entries = fs.listdir(cat_resolved)
        if not entries then
            error(err_prefix .. cat_dir, 0)
        end
        table.sort(entries)

        for _, pf in ipairs(entries) do
            if pf:sub(1, 9) == "-MERGING-" or pf:sub(1, 11) == "-UNMERGING-" or pf:sub(1, 4) == ".tmp" then
                error("incomplete Portage transaction in " .. fs.join(cat_dir, pf), 0)
            end
            if not pf:match("^[%w_][%w+._-]*$") then
                error(err_prefix .. db_dir .. ": invalid package entry " .. category .. "/" .. tostring(pf), 0)
            end
            local pkg_dir = fs.join(cat_resolved, pf)
            local pkg_linfo = fs.lstat(pkg_dir)
            if not pkg_linfo or pkg_linfo.is_link or not pkg_linfo.is_dir then
                error(err_prefix .. db_dir .. ": unsafe symlink or non-directory " .. pkg_dir, 0)
            end
            local pkg_resolved = fs.realpath(pkg_dir)
            if not pkg_resolved or pkg_resolved:sub(1, #root_prefix) ~= root_prefix then
                error(err_prefix .. db_dir .. ": path resolves outside target root " .. pkg_dir, 0)
            end
            if fs.C.access(pkg_resolved, bit.bor(read_ok, exec_ok)) ~= 0 then
                error(err_prefix .. pkg_dir, 0)
            end
            local pn = portage_pn(pf)
            if not pn then
                error("malformed Portage package name " .. category .. "/" .. pf, 0)
            end
            local atom = category .. "/" .. pn
            installed[atom] = true

            local contents_path = fs.join(pkg_resolved, "CONTENTS")
            local contents_linfo = fs.lstat(contents_path)
            if not contents_linfo then
                error("missing required Portage CONTENTS file " .. contents_path .. " for installed package " .. atom, 0)
            end
            if contents_linfo.is_link or not contents_linfo.is_file then
                error("cannot read Portage CONTENTS " .. contents_path .. ": unsafe symlink or non-regular file", 0)
            end
            local contents_resolved = fs.realpath(contents_path)
            if not contents_resolved or contents_resolved:sub(1, #root_prefix) ~= root_prefix then
                error("cannot read Portage CONTENTS " .. contents_path .. ": path resolves outside target root", 0)
            end
            if fs.C.access(contents_resolved, read_ok) ~= 0 then
                error("cannot read Portage CONTENTS " .. contents_path, 0)
            end

            if wanted then
                local raw_contents = read_target_file(root_prefix, contents_path,
                    "cannot read Portage CONTENTS " .. contents_path)
                if raw_contents == nil then
                    error("missing required Portage CONTENTS file " .. contents_path .. " for installed package " .. atom, 0)
                end
                local function record_owner(rel)
                    if not rel then return end
                    if wanted[rel] then
                        owners[rel] = owners[rel] or {}
                        owners[rel][atom] = true
                    end
                    local alias = merged_usr_alias(root_real, root_prefix, rel)
                    if alias and wanted[alias] then
                        owners[alias] = owners[alias] or {}
                        owners[alias][atom] = true
                    end
                end
                parse_portage_contents(raw_contents, contents_path, record_owner)
            end
        end
    end

    return installed, owners
end

function M.missing_portage_packages(root, packages)
    local installed = portage_database(root)
    local missing = {}
    for _, atom in ipairs(packages) do
        assert(type(atom) == "string" and atom:match("^[%w_][%w+._-]*/[%w_][%w+._-]*$"),
            "invalid Portage package atom")
        if not installed[atom] then missing[#missing + 1] = atom end
    end
    return missing
end

local openrc_shared_executables = {
    "etc/init.d/dbus",
    "etc/init.d/elogind",
    "usr/bin/dbus-run-session",
    "usr/bin/loginctl",
    "usr/bin/lua5.5",
}

local function target_file_problem(root, prefix, path, mode, message)
    local resolved = fs.realpath(fs.join(root, path))
    if not resolved or resolved:sub(1, #prefix) ~= prefix
        or not fs.is_file(resolved) or fs.C.access(resolved, mode) ~= 0 then
        return message
    end
end

local function openrc_init_problems(root, prefix, label, openrc_paths)
    local problems = {}
    if fs.lexists(fs.join(root, "run/systemd/system")) then
        problems[#problems + 1] = ("wrong init: systemd is active (/run/systemd/system); %s OpenRC required"):format(label)
    end
    for _, path in ipairs(openrc_paths) do
        local problem = target_file_problem(root, prefix, path, exec_ok, ("missing %s executable /%s"):format(label, path))
        if problem then problems[#problems + 1] = problem end
    end
    for _, path in ipairs(openrc_shared_executables) do
        local problem = target_file_problem(root, prefix, path, exec_ok, ("missing %s executable /%s"):format(label, path))
        if problem then problems[#problems + 1] = problem end
    end
    return problems
end

local function openrc_service_enabled(root, service)
    for _, level in ipairs({ "sysinit", "boot", "default" }) do
        if fs.lexists(fs.join(root, "etc/runlevels/" .. level .. "/" .. service)) then return true end
    end
    return false
end

-- One program sets the clock from the network. These are the services, on any
-- of the rootstocks, that do.
local clock_services = { "chronyd", "ntpd", "openntpd", "isc-ntpd", "ntp-client", "busybox-ntpd" }

local function sets_clock(enabled)
    for _, service in ipairs(clock_services) do
        if enabled(service) then return true end
    end
    return false
end

local function openrc_sets_clock(root)
    return sets_clock(function(service) return openrc_service_enabled(root, service) end)
end

local gentoo_runtime_executables = {
    "usr/bin/emerge",
    "usr/bin/rc-update",
    "usr/libexec/xdg-desktop-portal",
}

local gentoo_runtime_files = {
    { "usr/share/icons/Adwaita/cursors/left_ptr", "x11-themes/adwaita-icon-theme" },
    { "usr/share/fonts/symbols-nerd-font/SymbolsNerdFontMono-Regular.ttf", "media-fonts/symbols-nerd-font" },
}

function M.gentoo_openrc_problems(root)
    local root_real = fs.realpath(root)
    local prefix = (root_real or root) == "/" and "/" or ((root_real or root) .. "/")
    local problems = openrc_init_problems(root, prefix, "Gentoo", { "usr/bin/openrc", "usr/bin/rc-service" })
    for _, path in ipairs(gentoo_runtime_executables) do
        local problem = target_file_problem(root, prefix, path, exec_ok, "missing Gentoo executable /" .. path)
        if problem then problems[#problems + 1] = problem end
    end
    for _, entry in ipairs(gentoo_runtime_files) do
        local path, package = table.unpack(entry)
        local problem = target_file_problem(root, prefix, path, read_ok,
            ("missing Gentoo file /%s (Portage package: %s)"):format(path, package))
        if problem then problems[#problems + 1] = problem end
    end
    local ok, installed_or_err = pcall(portage_database, root)
    if not ok then
        problems[#problems + 1] = tostring(installed_or_err)
    elseif installed_or_err["sys-apps/systemd"] then
        problems[#problems + 1] = "wrong init: sys-apps/systemd is installed; Gentoo OpenRC required"
    end
    return problems
end

-- Commands that enable Gentoo's desktop OpenRC services and chrony. udev is
-- already in sysinit on Gentoo and sys-auth/polkit is D-Bus-activated (no init script).
function M.gentoo_openrc_service_commands(root)
    local commands = {}
    for _, service in ipairs({ "dbus", "elogind" }) do
        if not openrc_service_enabled(root, service) then
            commands[#commands + 1] = ("rc-update add %s default && rc-service %s start"):format(service, service)
        end
    end
    if not openrc_sets_clock(root) then
        commands[#commands + 1] = "rc-update add chronyd default && rc-service chronyd start"
    end
    return commands
end

-- The network menu uses NetworkManager (init script /etc/init.d/NetworkManager),
-- which D-Bus-activates wpa_supplicant and conflicts with standalone dhcpcd,
-- wpa_supplicant, or net.<iface> (other than net.lo) services. Returns the
-- handover commands and the exact commands that restore the runlevels found,
-- or nil and a reason when an entry is not a plain symlink.
function M.gentoo_network_commands(root)
    if openrc_service_enabled(root, "NetworkManager") then return {}, {} end
    local conflicts = {}
    for _, level in ipairs({ "boot", "default" }) do
        local level_dir = fs.join(root, "etc/runlevels/" .. level)
        if fs.is_dir(level_dir) then
            local entries = assert(fs.listdir(level_dir))
            table.sort(entries)
            for _, name in ipairs(entries) do
                local is_conflict = name == "dhcpcd" or name == "wpa_supplicant"
                    or (name:sub(1, 4) == "net." and name ~= "net.lo")
                if is_conflict then
                    local path = fs.join(level_dir, name)
                    local target = fs.is_link(path) and fs.readlink(path)
                    if not target or not target:match("^[%w/._%-]+$") then
                        return nil, ("/etc/runlevels/%s/%s is not a plain service link"):format(level, name)
                    end
                    conflicts[#conflicts + 1] = { name = name, level = level }
                end
            end
        end
    end
    local commands, revert = {}, { "rc-service NetworkManager stop && rc-update del NetworkManager default" }
    for _, entry in ipairs(conflicts) do
        commands[#commands + 1] = ("rc-update del %s %s && rc-service %s stop"):format(entry.name, entry.level, entry.name)
    end
    commands[#commands + 1] = "rc-update add NetworkManager default && rc-service NetworkManager start"
    for _, entry in ipairs(conflicts) do
        revert[#revert + 1] = ("rc-update add %s %s && rc-service %s start"):format(entry.name, entry.level, entry.name)
    end
    return commands, revert
end

local void_runtime_executables = {
    "usr/bin/xbps-install",
    "usr/bin/xbps-query",
    "usr/bin/runit",
    "usr/bin/sv",
    "etc/sv/dbus/run",
    "etc/sv/elogind/run",
    "etc/sv/polkitd/run",
    "etc/sv/NetworkManager/run",
    "usr/bin/dbus-run-session",
    "usr/bin/loginctl",
    "usr/bin/lua5.5",
    "usr/libexec/xdg-desktop-portal",
}

local void_runtime_files = {
    { "usr/share/icons/Adwaita/cursors/left_ptr", "adwaita-icon-theme" },
    { "usr/share/fonts/noto/NotoSans-Regular.ttf", "noto-fonts-ttf" },
    { "usr/share/fonts/noto/NotoSansMono-Regular.ttf", "noto-fonts-ttf" },
    { "usr/share/fonts/NerdFonts/ttf/symbols/SymbolsNerdFontMono-Regular.ttf", "nerd-fonts-symbols-ttf" },
}

function M.runit_problems(root)
    local problems = {}
    local prefix = root == "/" and "/" or root .. "/"
    for _, path in ipairs(void_runtime_executables) do
        local resolved = fs.realpath(fs.join(root, path))
        if not resolved or resolved:sub(1, #prefix) ~= prefix
            or not fs.is_file(resolved) or fs.C.access(resolved, exec_ok) ~= 0 then
            problems[#problems + 1] = "missing Void executable /" .. path
        end
    end
    for _, entry in ipairs(void_runtime_files) do
        local path, package = table.unpack(entry)
        local resolved = fs.realpath(fs.join(root, path))
        if not resolved or resolved:sub(1, #prefix) ~= prefix
            or not fs.is_file(resolved) or fs.C.access(resolved, read_ok) ~= 0 then
            problems[#problems + 1] = ("missing Void file /%s (xbps package: %s)"):format(path, package)
        end
    end
    local ok, err = pcall(xbps_database, root)
    if not ok then
        problems[#problems + 1] = tostring(err)
    end
    return problems
end

-- Commands that enable the runit services a desktop needs. Grow prints them
-- and leaves /var/service changes to the person installing.
function M.runit_service_commands(root)
    local function enabled(service)
        return fs.lexists(fs.join(root, "var/service/" .. service))
    end
    local commands = {}
    if fs.is_file(fs.join(root, "etc/sv/udevd/run")) and not enabled("udevd") then
        commands[#commands + 1] = "ln -s /etc/sv/udevd /var/service/"
    end
    for _, service in ipairs({ "dbus", "elogind", "polkitd" }) do
        if not enabled(service) then
            commands[#commands + 1] = ("ln -s /etc/sv/%s /var/service/"):format(service)
        end
    end
    if not sets_clock(enabled) then
        commands[#commands + 1] = "ln -s /etc/sv/chronyd /var/service/"
    end
    return commands
end

-- The network menu uses NetworkManager, which D-Bus-activates wpa_supplicant
-- and conflicts with standalone dhcpcd or wpa_supplicant services.
-- runit_service_commands enables D-Bus. Returns the handover commands and
-- the commands that restore the links found, or nil and a reason when an
-- entry is not a plain symlink that the undo can recreate exactly.
function M.runit_network_commands(root)
    if fs.lexists(fs.join(root, "var/service/NetworkManager")) then return {}, {} end
    local commands, revert, conflicts = {}, { "rm -f /var/service/NetworkManager" }, {}
    for _, service in ipairs({ "dhcpcd", "wpa_supplicant" }) do
        local path = fs.join(root, "var/service/" .. service)
        if fs.lexists(path) then
            local target = fs.is_link(path) and fs.readlink(path)
            if not target or not target:match("^[%w/._%-]+$") then
                return nil, ("/var/service/%s is not a plain service link"):format(service)
            end
            conflicts[#conflicts + 1] = "/var/service/" .. service
            revert[#revert + 1] = ("ln -s %s /var/service/%s"):format(target, service)
        end
    end
    if #conflicts > 0 then
        commands[#commands + 1] = "rm -f " .. table.concat(conflicts, " ")
    end
    commands[#commands + 1] = "ln -s /etc/sv/NetworkManager /var/service/"
    return commands, revert
end

-- Read apk's installed database for the target, including offline roots.
-- F records name directories and R records name files within that directory.
local function apk_database(root, wanted)
    local path = fs.join(root, "lib/apk/db/installed")
    local db <close> = assert(io.open(path, "r"))
    local installed, owners = {}, {}
    local package, directory
    for line in db:lines() do
        local field = line:sub(1, 2)
        if field == "P:" then
            package, directory = line:sub(3), nil
            installed[package] = true
        elseif wanted and field == "F:" then
            directory = line:sub(3)
        elseif wanted and field == "R:" then
            assert(directory and package, "invalid apk file record")
            local name = directory .. "/" .. line:sub(3)
            if wanted[name] then
                owners[name] = owners[name] or {}
                owners[name][package] = true
            end
        end
    end
    return installed, owners
end

-- Our repack of a distribution package stands in for it. Asking apk for the
-- stock one would bring back the toolkit the repack leaves out.
local apk_replacements = { chromium = "chromium-tamlinux" }

function M.missing_apk_packages(root, packages)
    local installed = apk_database(root)
    local missing = {}
    for _, name in ipairs(packages) do
        assert(name:match("^[%w][%w+._-]*$"), "invalid apk package name")
        if not installed[name] and not installed[apk_replacements[name]] then missing[#missing + 1] = name end
    end
    return missing
end

function M.openrc_problems(root)
    local root_real = fs.realpath(root)
    local prefix = (root_real or root) == "/" and "/" or ((root_real or root) .. "/")
    local problems = openrc_init_problems(root, prefix, "Alpine", { "sbin/openrc", "sbin/rc-service" })
    local apk_problem = target_file_problem(root, prefix, "sbin/apk", exec_ok, "missing Alpine executable /sbin/apk")
    if apk_problem then problems[#problems + 1] = apk_problem end
    local login = fs.realpath(fs.join(root, "bin/login"))
    if not login or fs.basename(login) == "busybox" then
        problems[#problems + 1] = "/bin/login opens no desktop seat (apk package: util-linux-login)"
    end
    if not fs.is_file(fs.join(root, "lib/apk/db/installed")) then
        problems[#problems + 1] = "missing Alpine apk database"
    end
    return problems
end

M.alpine_pending = "Alpine OpenRC: this Grow action is not ready for Alpine."

-- Commands that turn on the services Alpine's desktop needs. Grow prints them
-- and leaves the boot configuration to the person installing.
function M.openrc_service_commands(root)
    local commands = {}
    if not openrc_service_enabled(root, "udev") then commands[1] = "setup-devd udev" end
    for _, service in ipairs({ "dbus", "elogind", "polkit" }) do
        if not openrc_service_enabled(root, service) then
            commands[#commands + 1] = ("rc-update add %s default && rc-service %s start"):format(service, service)
        end
    end
    -- This ntpd is BusyBox's own.
    if not openrc_sets_clock(root) then
        commands[#commands + 1] = "rc-update add ntpd default && rc-service ntpd start"
    end
    return commands
end

-- The network menu uses NetworkManager. Alpine's networking service keeps the
-- route of an unplugged cable, so one program must run every interface.
-- Return no commands when /etc/network/interfaces holds more than plain DHCP.
function M.openrc_network_commands(root)
    if fs.lexists(fs.join(root, "etc/runlevels/default/networkmanager")) then return {} end
    local path = fs.join(root, "etc/network/interfaces")
    local names = {}
    for line in lines(fs.is_file(path) and assert(fs.read_file(path)) or "") do
        local text = line:match("^%s*(.-)%s*$")
        local name = text:match("^iface%s+([%w._-]+)%s+inet%s+dhcp$")
        if name then names[#names + 1] = name
        elseif text ~= "" and text:sub(1, 1) ~= "#" and text ~= "iface lo inet loopback"
            and not text:match("^auto%s+[%w._-]+$") then
            return nil
        end
    end
    local start = "rc-update add networkmanager default && rc-service networkmanager start"
    local commands = { "rc-update add wpa_supplicant default && rc-service wpa_supplicant start" }
    if #names > 0 then
        commands[2] = "cp /etc/network/interfaces /etc/network/interfaces.before-networkmanager"
        start = "ifdown " .. table.concat(names, " ")
            .. "; printf 'auto lo\\niface lo inet loopback\\n' >/etc/network/interfaces; " .. start
    end
    commands[#commands + 1] = start
    return commands
end

function M.lua_command(root)
    local stock = M.detect_rootstock(root)
    return (stock == "alpine-openrc" or stock == "void-runit" or stock == "gentoo-openrc")
        and "/usr/bin/lua5.5" or "/usr/bin/lua"
end

-- Receipts without a rootstock are Arch builds. They predate the field.
function M.require_rootstock(root, receipt)
    local built, target = receipt.rootstock or "arch-systemd", M.detect_rootstock(root) or "arch-systemd"
    assert(built == target, ("this cultivar was built for %s, but the target is %s"):format(built, target))
end

-- Old receipts have no package list. Use the actual staged commands to
-- avoid adding requirements to a rollback that predates these features.
function M.feature_packages(receipt)
    local bin = "usr/lib/tamlinux/current/bin/"
    local packages = {}
    for command, package in pairs({ ["tam-clif-fetch"] = "isync", ["tam-taos"] = "poppler-glib",
        ["tam-pkg-install"] = "fzf" }) do
        if receipt.files[bin .. command] then packages[#packages + 1] = package end
    end
    return packages
end

function M.runtime_problems(root, packages)
    local rootstock = M.detect_rootstock(root)
    if rootstock == "alpine-openrc" then return M.openrc_problems(root) end
    if rootstock == "void-runit" then return M.runit_problems(root) end
    if rootstock == "gentoo-openrc" then return M.gentoo_openrc_problems(root) end
    if rootstock ~= "arch-systemd" then return { "runtime preflight requires x86_64 Arch Linux with systemd" } end

    local requirements, seen, problems = {}, {}, {}
    local commands = { table.unpack(runtime_commands) }
    local required_files = { table.unpack(runtime_files) }
    if M.native_browser(root) then
        required_files = {}
        for _, entry in ipairs(runtime_files) do
            if entry[2] ~= "xdg-desktop-portal-gtk" then required_files[#required_files + 1] = entry end
        end
        required_files[#required_files + 1] = { "etc/xdg/xdg-desktop-portal/tam-pane-portals.conf", "chromium-tamlinux" }
    end
    for _, spec in ipairs(packages or {}) do
        if spec == "isync" then commands[#commands + 1] = { "mbsync", spec }
        elseif spec == "fzf" then commands[#commands + 1] = { "fzf", spec }
        elseif spec == "poppler-glib" then
            required_files[#required_files + 1] = { "usr/lib/libpoppler-glib.so", spec }
        end
    end
    for _, group in ipairs({ commands, required_files }) do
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
    for _, entry in ipairs(commands) do
        local name, package = table.unpack(entry)
        if not M.native_file(root, "usr/bin/" .. name, exec_ok) then
            problems[#problems + 1] = ("missing native executable /usr/bin/%s (Arch package: %s)"):format(name, package)
        end
    end
    for _, entry in ipairs(required_files) do
        local path, package = table.unpack(entry)
        if not M.native_file(root, path, read_ok) then
            problems[#problems + 1] = ("missing native file /%s (Arch package: %s)"):format(path, package)
        end
    end
    return problems
end

function M.destination_owners(root, destinations)
    local paths, owners = {}, {}
    local stock = M.detect_rootstock(root)
    if stock == "alpine-openrc" then
        for _, path in ipairs(destinations) do paths[path] = true end
        local _, apk_owners = apk_database(root, paths)
        return apk_owners
    elseif stock == "void-runit" then
        for _, path in ipairs(destinations) do
            local rel = path:gsub("^/+", ""):gsub("/+$", "")
            if rel ~= "" then paths[rel] = true end
        end
        local _, xbps_owners = xbps_database(root, paths)
        return xbps_owners
    elseif stock == "gentoo-openrc" then
        for _, path in ipairs(destinations) do
            local rel = path:gsub("^/+", ""):gsub("/+$", "")
            if rel ~= "" then paths[rel] = true end
        end
        local _, portage_owners = portage_database(root, paths)
        return portage_owners
    end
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
    local stock = M.detect_rootstock(root)
    local label = stock == "alpine-openrc" and "apk"
        or (stock == "void-runit" and "xbps"
        or (stock == "gentoo-openrc" and "Portage" or "Arch"))
    for path, packages in pairs(M.destination_owners(root, destinations)) do
        for package in pairs(packages) do
            problems[#problems + 1] = ("source destination /%s is owned by %s package %s"):format(path, label, package)
        end
    end
    table.sort(problems)
    return problems
end

local function sys_path(sysfs_root, rel)
    if sysfs_root and sysfs_root ~= "" then
        return fs.join(sysfs_root, rel)
    end
    return "/" .. rel
end

local function read_first_line(path)
    if not fs.is_file(path) then return nil end
    local ok, data = pcall(fs.read_file, path)
    if not ok or not data then return nil end
    local first = trim(data:match("^([^\r\n]*)") or "")
    return first ~= "" and first or nil
end

local function list_sorted(dir)
    if not fs.is_dir(dir) then return {} end
    local ok, items = pcall(fs.listdir, dir)
    if not ok or not items then return {} end
    table.sort(items)
    return items
end

local function read_driver(base)
    local link = fs.join(base, "device/driver")
    if fs.is_link(link) then
        local ok, target = pcall(fs.readlink, link)
        if ok and target then return fs.basename(target) end
    end
    return read_first_line(fs.join(base, "driver")) or "unknown"
end

local function parse_nouveau_bool(val)
    if not val then return nil end
    if val == "1" or val == "Y" or val == "y" then return 1 end
    if val == "0" or val == "N" or val == "n" then return 0 end
    return nil
end

local function read_nouveau_cmdline(sysfs_root)
    local path = sys_path(sysfs_root, "proc/cmdline")
    if not fs.is_file(path) then return nil end
    local ok, raw = pcall(fs.read_file, path)
    if not ok or not raw then return nil end
    local val = nil
    for tok in raw:gmatch("%S+") do
        local v = tok:match("^nouveau%.atomic=(.+)$")
        if v then
            local parsed = parse_nouveau_bool(v)
            if parsed ~= nil then val = parsed end
        end
    end
    return val
end

local function read_nouveau_modprobe(sysfs_root, root)
    local base_root = sysfs_root ~= "" and sysfs_root or root
    local usr_dir = fs.join(base_root, "usr/lib/modprobe.d")
    local etc_dir = fs.join(base_root, "etc/modprobe.d")
    local by_name = {}
    for _, name in ipairs(list_sorted(usr_dir)) do
        if name:match("%.conf$") then
            by_name[name] = fs.join(usr_dir, name)
        end
    end
    for _, name in ipairs(list_sorted(etc_dir)) do
        if name:match("%.conf$") then
            by_name[name] = fs.join(etc_dir, name)
        end
    end
    local names = {}
    for name in pairs(by_name) do names[#names + 1] = name end
    table.sort(names)

    local val = nil
    for _, name in ipairs(names) do
        local ok, raw = pcall(fs.read_file, by_name[name])
        if ok and raw then
            for line in raw:gmatch("[^\r\n]+") do
                local cleaned = line:gsub("#.*$", "")
                local tokens = {}
                for tok in cleaned:gmatch("%S+") do tokens[#tokens + 1] = tok end
                if tokens[1] == "options" and tokens[2] == "nouveau" then
                    for i = 3, #tokens do
                        local v = tokens[i]:match("^atomic=(.+)$")
                        if v then
                            local parsed = parse_nouveau_bool(v)
                            if parsed ~= nil then val = parsed end
                        end
                    end
                end
            end
        end
    end
    return val
end

function M.hardware_diagnostics(opts)
    opts = opts or {}
    local sysfs_root = opts.sysfs_root or ""
    local root = opts.root or "/"
    local container = opts.container
    if container == nil then
        container = M.detect_container(root, opts.env)
    end
    local findings = {}
    if container then
        return {
            container = container,
            storage = {},
            network = {},
            gpus = {},
            has_nouveau = false,
            nv50_9400m = false,
            has_forcedeth = false,
            is_apple = false,
            applesmc = false,
            has_mbpfan = false,
            hid_apple = false,
            broadcom = { bcm4360 = false, bcm4331 = false, bcm4322 = false },
            findings = findings,
        }
    end
    local function add(id, severity, summary, action, help_ref)
        findings[#findings + 1] = {
            id = id,
            severity = severity,
            summary = summary,
            action = action,
            help_ref = help_ref,
        }
    end

    -- Storage (/sys/block)
    local storage = {}
    local internal_disks, removable_disks = 0, 0
    local block_dir = sys_path(sysfs_root, "sys/block")
    for _, name in ipairs(list_sorted(block_dir)) do
        if not name:match("^loop") and not name:match("^ram")
            and not name:match("^zram") and not name:match("^dm%-")
            and not name:match("^sr") then
            local base = fs.join(block_dir, name)
            local removable = read_first_line(fs.join(base, "removable")) == "1"
            if removable then removable_disks = removable_disks + 1
            else internal_disks = internal_disks + 1 end
            storage[#storage + 1] = { name = name, removable = removable }
        end
    end
    if #storage == 0 then
        add("storage", "warn", "No non-virtual storage devices detected.",
            "Check SATA/NVMe cable or external USB drive before installing.",
            "tamlinux/storage-stall.html")
    elseif internal_disks == 0 and removable_disks > 0 then
        add("storage", "info",
            ("Only removable storage detected (%d USB/removable disk(s), 0 internal)."):format(removable_disks),
            "If an internal SATA drive stalled boot (ata1: reset failed), installing to external USB is supported.",
            "tamlinux/storage-stall.html")
    end

    -- Network (/sys/class/net)
    local interfaces, wifi_count, has_forcedeth = {}, 0, false
    local net_dir = sys_path(sysfs_root, "sys/class/net")
    for _, name in ipairs(list_sorted(net_dir)) do
        if name ~= "lo" then
            local base = fs.join(net_dir, name)
            local wireless = fs.is_dir(fs.join(base, "wireless"))
            local driver = read_driver(base)
            if wireless then wifi_count = wifi_count + 1 end
            if driver == "forcedeth" then has_forcedeth = true end
            interfaces[#interfaces + 1] = { name = name, wireless = wireless, driver = driver }
        end
    end

    -- PCI scan for Broadcom Wi-Fi and older NVIDIA devices
    local bcm4360, bcm4331, bcm4322, nv50_9400m = false, false, false, false
    local pci_dir = sys_path(sysfs_root, "sys/bus/pci/devices")
    for _, dev in ipairs(list_sorted(pci_dir)) do
        local vend = read_first_line(fs.join(pci_dir, dev, "vendor"))
        local prod = read_first_line(fs.join(pci_dir, dev, "device"))
        if vend == "0x14e4" then
            if prod == "0x43a0" then bcm4360 = true
            elseif prod == "0x4331" then bcm4331 = true
            elseif prod == "0x432b" then bcm4322 = true end
        elseif vend == "0x10de" then
            if prod == "0x0863" or prod == "0x0861" then nv50_9400m = true
            elseif prod == "0x0ab0" or prod == "0x0d7d" then has_forcedeth = true end
        end
    end

    if #interfaces == 0 then
        local action = "Use offline removable media or a USB/Thunderbolt Ethernet adapter."
        if bcm4360 then
            action = "Broadcom BCM4360 detected: install broadcom-wl-dkms from offline media with matched linux and linux-headers."
        elseif bcm4322 or bcm4331 then
            action = "Broadcom Wi-Fi detected: install b43-fwcutter and b43-firmware, then reload b43."
        end
        add("network", "warn", "No network interfaces detected (loopback lo only).",
            action, "tamlinux/no-network.html")
    elseif (bcm4360 or bcm4331 or bcm4322) and wifi_count == 0 then
        local pkg = bcm4360 and "broadcom-wl-dkms (with matched linux/linux-headers)"
            or "b43-fwcutter and b43-firmware"
        add("broadcom_wifi", "warn", "Broadcom Wi-Fi PCI hardware detected with no active wireless interface.",
            "Install " .. pkg .. " for Wi-Fi support.", "tamlinux/no-network.html")
    end
    if has_forcedeth then
        add("forcedeth", "warn", "NVIDIA MCP79/MCP89 forcedeth Ethernet detected.",
            "Pass forcedeth.msi=0 forcedeth.msix=0 on the kernel command line and in /etc/modprobe.d/forcedeth.conf to avoid lockups.",
            "tamlinux/no-network.html")
    end

    -- Memory (/proc/meminfo)
    local mem_mib, swap_mib = nil, 0
    local meminfo_path = sys_path(sysfs_root, "proc/meminfo")
    if fs.is_file(meminfo_path) then
        local ok, raw = pcall(fs.read_file, meminfo_path)
        if ok and raw then
            local mt = raw:match("MemTotal:%s+(%d+)%s+kB")
            local st = raw:match("SwapTotal:%s+(%d+)%s+kB")
            if mt then mem_mib = math.floor(tonumber(mt) / 1024) end
            if st then swap_mib = math.floor(tonumber(st) / 1024) end
        end
    end
    if mem_mib and mem_mib <= 2560 and swap_mib < 1024 then
        add("memory", "warn",
            ("Low memory detected (%d MiB RAM, %d MiB swap)."):format(mem_mib, swap_mib),
            "Enable a 4 GiB swap partition before pacstrap or source builds and configure zram-generator.",
            "tamlinux/install-blockers.html")
    end

    -- DRM GPUs & nouveau
    local gpus, has_nouveau = {}, false
    local drm_dir = sys_path(sysfs_root, "sys/class/drm")
    local drm_entries = list_sorted(drm_dir)
    for _, name in ipairs(drm_entries) do
        if name:match("^card%d+$") then
            local driver = read_driver(fs.join(drm_dir, name))
            if driver == "nouveau" then has_nouveau = true end
            local connected = 0
            local prefix = name .. "-"
            for _, conn in ipairs(drm_entries) do
                if conn:sub(1, #prefix) == prefix then
                    if read_first_line(fs.join(drm_dir, conn, "status")) == "connected" then
                        connected = connected + 1
                    end
                end
            end
            gpus[#gpus + 1] = { card = name, driver = driver, connected = connected }
        end
    end
    if #gpus > 1 then
        local parts = {}
        for _, g in ipairs(gpus) do
            parts[#parts + 1] = ("%s(%s, %d connected)"):format(g.card, g.driver, g.connected)
        end
        add("dual_gpu", "info",
            ("Dual-GPU system detected (%d DRM cards: %s)."):format(#gpus, table.concat(parts, ", ")),
            "tam-pane 0.8.41+ automatically selects the GPU with connected display(s); set TAM_PANE_DRM_DEVICE to override.",
            "tamlinux/graphics-blockers.html")
    end
    local atomic_path = sys_path(sysfs_root, "sys/module/nouveau/parameters/atomic")
    local atomic_val = read_first_line(atomic_path)
    local nouveau_atomic, nouveau_atomic_requested, nouveau_atomic_source = nil, nil, nil
    if atomic_val then
        has_nouveau = true
        nouveau_atomic = parse_nouveau_bool(atomic_val)
        nouveau_atomic_source = "sysfs"
        if nouveau_atomic == 0 then
            add("nouveau_atomic", "warn", "nouveau atomic modesetting is disabled (atomic=0).",
                "Tamlinux 0.8.5 ships /usr/lib/modprobe.d/50-tamlinux-nouveau.conf (nouveau.atomic=1); run mkinitcpio -P or add nouveau.atomic=1 to the kernel command line if nouveau loads in initramfs.",
                "tamlinux/graphics-blockers.html")
        end
    else
        if fs.is_file(atomic_path) or fs.is_dir(sys_path(sysfs_root, "sys/module/nouveau")) then
            has_nouveau = true
        end
        if has_nouveau then
            local cmd_val = read_nouveau_cmdline(sysfs_root)
            if cmd_val ~= nil then
                nouveau_atomic_requested = cmd_val
                nouveau_atomic_source = "cmdline"
            else
                local mp_val = read_nouveau_modprobe(sysfs_root, root)
                if mp_val ~= nil then
                    nouveau_atomic_requested = mp_val
                    nouveau_atomic_source = "modprobe.d"
                end
            end

            if nouveau_atomic_requested == 0 then
                add("nouveau_atomic", "warn",
                    ("nouveau atomic modesetting is requested off (atomic=0 in %s; live parameter unreadable without root)."):format(nouveau_atomic_source),
                    "Enable nouveau.atomic=1 via /usr/lib/modprobe.d/50-tamlinux-nouveau.conf (run mkinitcpio -P if nouveau loads in initramfs) or on the kernel command line, and run as root to verify.",
                    "tamlinux/graphics-blockers.html")
            elseif nouveau_atomic_requested == 1 and nouveau_atomic_source == "cmdline" then
                add("nouveau_atomic", "info",
                    "nouveau.atomic=1 is requested on /proc/cmdline (live /sys/module/nouveau/parameters/atomic unreadable without root).",
                    "Run as root to verify /sys/module/nouveau/parameters/atomic if tam-pane fails to start.",
                    "tamlinux/graphics-blockers.html")
            elseif nouveau_atomic_requested == 1 and nouveau_atomic_source == "modprobe.d" then
                add("nouveau_atomic", "warn",
                    "nouveau atomic modesetting could not be verified without root (modprobe.d requests atomic=1, which does not take effect if nouveau loads in initramfs).",
                    "Run as root to verify /sys/module/nouveau/parameters/atomic, or run mkinitcpio -P / add nouveau.atomic=1 to the kernel command line.",
                    "tamlinux/graphics-blockers.html")
            else
                add("nouveau_atomic", "warn",
                    "nouveau atomic modesetting could not be read without root and no nouveau.atomic=1 setting was found in /proc/cmdline or modprobe.d.",
                    "Enable nouveau.atomic=1 via /usr/lib/modprobe.d/50-tamlinux-nouveau.conf (run mkinitcpio -P if nouveau loads in initramfs) or on the kernel command line, or run as root to verify.",
                    "tamlinux/graphics-blockers.html")
            end
        end
    end
    if nv50_9400m then
        add("geforce_9400m", "warn", "NVIDIA GeForce 9400M (NVAC) detected.",
            "If 3D faults blank the screen, force Mesa software rendering (llvmpipe) in ~/.bash_profile.",
            "tamlinux/graphics-blockers.html")
    end

    -- Apple hardware (DMI, applesmc/mbpfan, hid_apple)
    local dmi_dir = sys_path(sysfs_root, "sys/class/dmi/id")
    local vendor = read_first_line(fs.join(dmi_dir, "sys_vendor"))
        or read_first_line(fs.join(dmi_dir, "board_vendor")) or ""
    local product = read_first_line(fs.join(dmi_dir, "product_name")) or ""
    local is_apple = vendor:lower():find("apple", 1, true) ~= nil
        or product:lower():find("mac", 1, true) ~= nil
    local applesmc = false
    local hwmon_dir = sys_path(sysfs_root, "sys/class/hwmon")
    for _, entry in ipairs(list_sorted(hwmon_dir)) do
        if read_first_line(fs.join(hwmon_dir, entry, "name")) == "applesmc" then
            applesmc = true
            is_apple = true
            break
        end
    end
    local hid_apple = fs.is_dir(sys_path(sysfs_root, "sys/module/hid_apple"))
    local fnmode = hid_apple and read_first_line(sys_path(sysfs_root, "sys/module/hid_apple/parameters/fnmode")) or nil
    local mbpfan_bin = sysfs_root ~= "" and fs.join(sysfs_root, "usr/bin/mbpfan") or fs.join(root, "usr/bin/mbpfan")
    local has_mbpfan = fs.is_file(mbpfan_bin)
    if is_apple then
        if applesmc and not has_mbpfan then
            add("applesmc", "warn", "Apple SMC detected without mbpfan installed.",
                "Install and enable mbpfan before running heavy source builds to prevent thermal throttling.",
                "tamlinux/install.html")
        elseif applesmc then
            add("applesmc", "info", "Apple SMC detected with mbpfan available.",
                "Ensure mbpfan.service is active during source builds.",
                "tamlinux/install.html")
        end
        if hid_apple then
            add("hid_apple", "info",
                ("Apple keyboard module hid_apple loaded (fnmode=%s)."):format(fnmode or "unknown"),
                "Verify F1/F2 display and F5/F6 keyboard backlight keys after desktop login.",
                "tamlinux/install.html")
        end
    end

    return {
        storage = storage,
        network = interfaces,
        mem_mib = mem_mib,
        swap_mib = swap_mib,
        gpus = gpus,
        has_nouveau = has_nouveau,
        nouveau_atomic = nouveau_atomic,
        nouveau_atomic_requested = nouveau_atomic_requested,
        nouveau_atomic_source = nouveau_atomic_source,
        nv50_9400m = nv50_9400m,
        has_forcedeth = has_forcedeth,
        is_apple = is_apple,
        applesmc = applesmc,
        has_mbpfan = has_mbpfan,
        hid_apple = hid_apple,
        fnmode = fnmode,
        broadcom = { bcm4360 = bcm4360, bcm4331 = bcm4331, bcm4322 = bcm4322 },
        findings = findings,
    }
end

function M.format_hardware_diagnostics(diag)
    if not diag or #diag.findings == 0 then return nil end
    local out = { "Hardware diagnostics:" }
    for _, f in ipairs(diag.findings) do
        out[#out + 1] = ("  [%s] %s: %s"):format(f.severity, f.id, f.summary)
        if f.action and f.action ~= "" then
            out[#out + 1] = "    Action: " .. f.action
        end
        if f.help_ref and f.help_ref ~= "" then
            out[#out + 1] = "    Help:   " .. f.help_ref
        end
    end
    return table.concat(out, "\n")
end

return M
