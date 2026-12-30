-- Arrange a staged cultivar into the unified source-install layout.
local bit = require("bit")
local fs = require("tam.posix")
local ffi = require("ffi")
local json = require("tam.json")
local proc = require("tam.proc")
local sha256 = require("tam.sha256")

local M = {}
M.current = "/usr/lib/tamlinux/current"
local bin_link = "/usr/bin/tamlinux"
local browser_policy_exec = "/usr/lib/tamlinux/browser-policy-exec"
local services_dropin = "50-tamlinux-services.conf"
local private_file_mode = tonumber("600", 8)
local data_file_mode = tonumber("644", 8)
local executable_mode = tonumber("755", 8)
local execute_bits = tonumber("111", 8)

local profile_script = [=[
# Tamlinux cultivar commands and shared data.
# Including /usr/lib/tamlinux/current/bin in PATH lets man-db discover
# /usr/lib/tamlinux/current/share/man automatically after /etc/profile unsets MANPATH.
# ~/.local/bin comes first, also when it does not exist yet, so a program put
# there is used until it is removed. An entry further back is moved.
if [ -n "${HOME:-}" ]; then
  case ":${PATH:-}:" in
    ":$HOME/.local/bin:"*) ;;
    *":$HOME/.local/bin:"*)
      PATH=":$PATH:"
      PATH="${PATH%%":$HOME/.local/bin:"*}:${PATH#*":$HOME/.local/bin:"}"
      PATH="${PATH#:}"
      PATH="$HOME/.local/bin:${PATH%:}"
      ;;
    *) PATH="$HOME/.local/bin${PATH:+:$PATH}" ;;
  esac
  export PATH
fi
if [ -d /usr/bin/tamlinux ]; then
  case ":${PATH:-}:" in
    *:/usr/bin/tamlinux:*) ;;
    *) PATH="${PATH:+$PATH:}/usr/bin/tamlinux" ;;
  esac
  export PATH
fi
if [ -d /usr/lib/tamlinux/current/bin ]; then
  case ":${PATH:-}:" in
    *:/usr/lib/tamlinux/current/bin:*) ;;
    *) PATH="${PATH:+$PATH:}/usr/lib/tamlinux/current/bin" ;;
  esac
  export PATH
fi
if [ -d /usr/lib/tamlinux/current/share ]; then
  case ":${XDG_DATA_DIRS:-/usr/local/share:/usr/share}:" in
    *:/usr/lib/tamlinux/current/share:*) ;;
    *) XDG_DATA_DIRS="${XDG_DATA_DIRS:-/usr/local/share:/usr/share}:/usr/lib/tamlinux/current/share" ;;
  esac
  export XDG_DATA_DIRS
fi
# The login welcome says to type hi. Bash and tam-clam have these shortcuts
# in their own settings; other shells, such as Alpine's ash, read only this.
case $- in
  *i*)
    command -v hi >/dev/null 2>&1 || alias hi='tam hi'
    command -v hello >/dev/null 2>&1 || alias hello='tam hi'
    command -v start >/dev/null 2>&1 || alias start='tam go'
    # Greet once per console or SSH login, not in terminals, su or scripts.
    # A .hushlogin file in the home directory turns this off.
    (
      parent=
      read -r parent 2>/dev/null </proc/$PPID/comm
      case $parent in
        login) remote= ;;
        sshd*) remote=1 ;;
        *) exit ;;
      esac
      [ -d "${HOME:-}" ] && [ ! -e "$HOME/.hushlogin" ] || exit
      LC_ALL=C; export LC_ALL
      umask 077
      name=$(id -un) host=
      read -r host 2>/dev/null </proc/sys/kernel/hostname
      desktop=
      if [ -z "$remote" ] && [ "$(id -u)" != 0 ] && command -v tam-desktop >/dev/null 2>&1; then desktop=1; fi
      state=${XDG_STATE_HOME:-$HOME/.local/state}/tamlinux record= last= known=
      record=$state/last_login
      if [ -d "$state" ]; then known=1; fi
      if [ -f "$record" ]; then read -r last 2>/dev/null <"$record"; fi
      case $last in *[!0-9]* | ???????????*) last= ;; esac
      saved=
      if mkdir -p "$state" 2>/dev/null && date +%s 2>/dev/null >"$record.$$" &&
        mv -f "$record.$$" "$record" 2>/dev/null; then saved=1; fi
      when=
      if [ -n "$last" ]; then
        year=
        [ "$(date -d "@$last" +%Y 2>/dev/null)" = "$(date +%Y)" ] || year=', %Y'
        when=$(date -d "@$last" "+%A, %B %-d$year at %-I:%M %p" 2>/dev/null)
      fi
      if [ -n "$when" ]; then
        printf '\nWelcome back, %s. Your last login was %s.\n' "$name" "$when"
        if [ -n "$desktop" ]; then echo 'Type tam-desktop to start the desktop, or hi for the tour.'
        else echo 'Type hi for the tour, or tam help to see what else you can do.'; fi
      else
        if [ -n "$saved" ] && [ -z "$known" ]; then
          printf '\nHello, %s. This is your first login on %s.\n\n' "$name" "$host"
        else
          printf '\nHello, %s. Welcome to Tamlinux on %s.\n\n' "$name" "$host"
        fi
        echo '  hi            take a short tour'
        if [ -n "$desktop" ]; then echo '  tam-desktop   start the desktop'; fi
        echo '  tam help      see what else you can do'
        echo '  exit          log out'
      fi
      echo
    )
    if [ -r /usr/lib/tamlinux/current/share/tam-balm/at-login.sh ]; then
      TAM_BALM_DEFAULT_LOGIN=$(command -v tam-balm || echo /usr/lib/tamlinux/current/bin/tam-balm)
      . /usr/lib/tamlinux/current/share/tam-balm/at-login.sh
      unset TAM_BALM_DEFAULT_LOGIN
    fi
    ;;
esac
]=]
M.profile_script = profile_script

local environment_d_conf = [=[
# Expose Tamlinux cultivar commands and shared data to systemd user sessions.
# A program in ~/.local/bin comes first, until it is removed.
PATH=${HOME}/.local/bin:${PATH}:/usr/bin/tamlinux:/usr/lib/tamlinux/current/bin
XDG_DATA_DIRS=${XDG_DATA_DIRS:-/usr/local/share:/usr/share}:/usr/lib/tamlinux/current/share
]=]
M.environment_d_conf = environment_d_conf

local data_paths = {
    [=[$(dirname "$(readlink -f "$0")")/../share/tamlinux]=],
    [=[$(dirname "$(readlink -f -- "$0")")/../share/tamlinux]=],
    [=[$(dirname "$(dirname "$(readlink -f "$0")")")/share/tamlinux]=],
    [=[$bin_dir/../share/tamlinux]=],
    [=[$base/../share/tamlinux]=],
    [=[$prefix/share/tamlinux]=],
    [=[$root/share/tamlinux]=],
}

local function replace(text, from, to)
    return (text:gsub(from:gsub("(%W)", "%%%1"), function() return to end))
end

local function is_under(path, root)
    return path == root or path:sub(1, #root + 1) == root .. "/"
end

local function sorted_keys(map)
    local keys = {}
    for key in pairs(map) do keys[#keys + 1] = key end
    table.sort(keys)
    return keys
end

local function read(path)
    return assert(fs.read_file(path))
end

local function write(path, data)
    local stream = assert(io.open(path, "wb"))
    local ok, err = stream:write(data)
    local closed, close_error = stream:close()
    assert(ok, err)
    assert(closed, close_error)
end

local function put(path, data, mode)
    assert(fs.makedirs(fs.dirname(path)))
    local fd = ffi.C.open(path, bit.bor(fs.O_WRONLY, fs.O_CREAT, fs.O_EXCL, fs.O_NOFOLLOW),
        ffi.cast("mode_t", private_file_mode))
    assert(fd >= 0, path .. ": " .. fs.strerror())
    local offset = 0
    local bytes = ffi.cast("const char *", data)
    local ok, err = true, nil
    while offset < #data do
        local count = tonumber(ffi.C.write(fd, bytes + offset, #data - offset))
        if count > 0 then
            offset = offset + count
        elseif count == 0 or ffi.errno() ~= fs.EINTR then
            ok, err = false, fs.strerror()
            break
        end
    end
    if ok and ffi.C.fchmod(fd, mode or data_file_mode) ~= 0 then
        ok, err = false, fs.strerror()
    end
    local closed = ffi.C.close(fd)
    assert(ok, path .. ": " .. tostring(err))
    assert(closed == 0, path .. ": " .. fs.strerror())
end

local function move_tree(source, destination)
    assert(fs.is_dir(source) and not fs.is_link(source) and not fs.lexists(destination),
        "Expected a real staged directory and a new destination for " .. fs.basename(source))
    assert(fs.makedirs(fs.dirname(destination)))
    assert(fs.rename(source, destination))
end

local function copy_tree(source, destination)
    assert(not fs.lexists(destination), "Staged directory already exists: " .. destination)
    assert(fs.makedirs(fs.dirname(destination)))
    local result = proc.run({ "/bin/cp", "-RL", "--preserve=mode,timestamps", "--", source, destination },
        { capture = true })
    assert(result.code == 0, result.stderr)
end

function M.staging_root(prefix, destdir)
    local required = "layout requires PREFIX=" .. M.current .. " and an absolute staging DESTDIR"
    assert(prefix == M.current and destdir:sub(1, 1) == "/", required)
    local result = proc.run({ "/usr/bin/realpath", "-m", "--", destdir }, { capture = true })
    assert(result.code == 0, result.stderr)
    local stage = result.stdout:gsub("\n$", "")
    assert(stage ~= "/", required)
    assert(not is_under(stage, "/usr") and not is_under(stage, "/etc"),
        "DESTDIR must be a staging directory outside the system installation")
    return stage
end

local session_commands = {
    ["tam-desktop"] = true, ["tam-shell"] = true,
    ["tam-pane-session"] = true, ["tam-session-init"] = true,
}

local function render_session(content, current)
    local config = [=[config="${XDG_CONFIG_HOME:-$HOME/.config}/tamlinux/session/tam-pane.lua"]=]
    assert(content:find(config, 1, true), "Expected the installed session launch sequence")
    local initialize = ('/usr/bin/lua5.5 -E "%s/lib/tamlinux/grow/main.lua" session-ready --session pane || exit $?'):format(current)
    local _, config_count = content:gsub(config:gsub("(%W)", "%%%1"), "")
    assert(config_count == 1, "Expected the installed session launch sequence")
    -- tam-twig 0.4.16 ported the owner to LuaJIT; older pins still name the Python one.
    local owner = content:find('session-owner.lua" run ', 1, true)
        or content:find('session-owner.py" run ', 1, true)
    assert(owner, "Expected a known session owner")
    return replace(content, config, initialize .. "\n" .. config)
end

function M.render_commands(directory, current)
    current = current or M.current
    local share = current .. "/share/tamlinux"
    for _, name in ipairs(assert(fs.listdir(directory))) do
        local command = directory .. "/" .. name
        local info = fs.lstat(command)
        assert(info and info.is_file and bit.band(info.perm, execute_bits) ~= 0,
            "Expected a real executable in cultivar bin: " .. name)
        local data = read(command)
        if data:sub(1, 2) == "#!" then
            local content = data
            for _, path in ipairs(data_paths) do content = replace(content, path, share) end
            content = replace(content, 'self_dir.parent / "share/tamlinux/desktop/test-battery"',
                'Path("' .. share .. '/desktop/test-battery")')
            content = replace(content, 'dir .. "/../share/tamlinux/',
                '"' .. share .. '/')
            if name == "tam-desktop-test" then
                content = replace(content,
                    '    directory and directory .. "/../../../tests/test-battery" or "",\n', "")
                content = replace(content,
                    'directory and directory .. "/../share/tamlinux/desktop/test-battery" or ""',
                    '"' .. share .. '/desktop/test-battery"')
            end
            if session_commands[name] then
                local first, rest = content:match("^([^\n]*)\n?(.*)$")
                content = first .. '\nif [ -e /var/lib/tamlinux/pending.json ]; then\n'
                    .. '  echo "Tamlinux installation is incomplete. Recover from the console." >&2\n'
                    .. '  exit 1\nfi\n' .. rest
            end
            if name == "tam-pane-session" then content = render_session(content, current) end
            assert(not content:find("../share/tamlinux", 1, true),
                "Unmapped relative product data path in " .. name)
            if content ~= data then write(command, content) end
        end
    end
end

-- Alpine and Void ship the versioned interpreter. Keep this substitution inside
-- the staged cultivar so it never changes the system's Lua selection.
function M.alpine_interpreters(stage)
    local prefix = stage .. M.current
    local function render(path)
        local data = read(path)
        if data:sub(1, 2) ~= "#!" and not path:match("%.lua$") then return end
        local updated = data:gsub("/usr/bin/lua%f[^%w_.-]", "/usr/bin/lua5.5")
            :gsub("^#!/usr/bin/env lua\n", "#!/usr/bin/lua5.5\n")
            :gsub("^#!/usr/bin/env lua5%.5\n", "#!/usr/bin/lua5.5\n")
        -- Shell commands also start the interpreter by its bare name.
        if data:match("^#![^\n]*/b?a?sh%f[^%w]") then
            updated = updated:gsub("%f[%w_./-]lua ([-\"$])", "/usr/bin/lua5.5 %1")
                :gsub("%f[%w_./-]lua5%.5 ([-\"$])", "/usr/bin/lua5.5 %1")
        end
        if data ~= updated then write(path, updated) end
    end
    for _, dir in ipairs({ "/bin", "/share/tamlinux" }) do
        local directory = prefix .. dir
        if fs.is_dir(directory) then
            for _, entry in ipairs(fs.walk_files(directory, { include_links = true })) do
                if assert(fs.lstat(entry.path)).is_file then render(entry.path) end
            end
        end
    end
end

-- OpenRC and elogind read none of these directories.
local systemd_only = {
    "/usr/lib/systemd", "/usr/lib/environment.d", "/usr/share/libalpm", M.current .. "/share/systemd",
}
function M.drop_systemd(stage)
    for _, path in ipairs(systemd_only) do
        local directory = stage .. path
        if fs.lexists(directory) then
            assert(fs.is_dir(directory) and not fs.is_link(directory), "Expected a staged directory: " .. path)
            assert(fs.rmtree(directory))
        end
    end
end

local function trim(text)
    return (text:match("^%s*(.-)%s*$"))
end

local function wanted_targets(unit)
    local targets = {}
    local in_install = false
    for raw in read(unit):gmatch("[^\n]+") do
        local line = trim(raw)
        if line:match("^%[.*%]$") then
            in_install = line == "[Install]"
        elseif in_install then
            local value = line:match("^WantedBy%s*=(.*)$")
            if value then
                if trim(value) == "" then targets = {} end
                for target in value:gmatch("%S+") do targets[#targets + 1] = target end
            end
        end
    end
    return targets
end

local function add_wants(wants_by_target, target, unit)
    assert(not target:find("/", 1, true) and target ~= "." and target ~= "..",
        "Unsafe WantedBy target: " .. target)
    local wants = wants_by_target[target] or {}
    wants[unit] = true
    wants_by_target[target] = wants
end

local function collect_wants(wants_by_target, unit)
    for _, target in ipairs(wanted_targets(unit)) do
        add_wants(wants_by_target, target, fs.basename(unit))
    end
end

local function write_dropins(directory, wants_by_target, merge)
    for _, target in ipairs(sorted_keys(wants_by_target)) do
        local path = directory .. "/" .. target .. ".d/" .. services_dropin
        local wants = wants_by_target[target]
        if merge and fs.lexists(path) then
            assert(fs.is_file(path) and not fs.is_link(path), "Expected a regular drop-in: " .. services_dropin)
            local listed = read(path):match("^%[Unit%]\r?\nWants=([^\r\n]*)\r?\n?$")
            assert(listed, "Unexpected Tamlinux services drop-in for " .. target)
            for name in listed:gmatch("%S+") do wants[name] = true end
            assert(fs.unlink(path))
        end
        put(path, "[Unit]\nWants=" .. table.concat(sorted_keys(wants), " ") .. "\n")
    end
end

function M.adopt_component_units(stage, current)
    local private = stage .. (current or M.current)
    local source = private .. "/share/systemd/user"
    local adopted = {}
    if not fs.lexists(source) then return adopted end
    assert(fs.is_dir(source) and not fs.is_link(source), "Expected a real staged directory at " .. source)
    local units = stage .. "/usr/lib/systemd/user"
    local wants_by_target = {}
    for _, name in ipairs(assert(fs.listdir(source))) do
        local unit, destination = source .. "/" .. name, units .. "/" .. name
        assert(fs.is_file(unit) and not fs.is_link(unit), "Expected a regular user unit file: " .. name)
        assert(not fs.lexists(destination), "Two components stage user unit " .. name)
        collect_wants(wants_by_target, unit)
        assert(fs.makedirs(units))
        assert(fs.rename(unit, destination))
        adopted[#adopted + 1] = name
    end
    assert(ffi.C.rmdir(source) == 0, fs.strerror())
    ffi.C.rmdir(fs.dirname(source))
    write_dropins(units, wants_by_target, true)
    return adopted
end

local json_format = { sort_keys = true, ensure_ascii = true }

local function copy_vendor_defaults(stage, native, wants_by_target)
    local base = native .. "/defaults"
    local root = base .. "/root"
    local entries = json.decode(read(base .. "/origins.json")).files
    for _, name in ipairs(sorted_keys(entries)) do
        local record = entries[name]
        assert((name:sub(1, 8) == "usr/lib/" or name:sub(1, 10) == "usr/share/")
            and not ("/" .. name .. "/"):find("/../", 1, true), "Unsafe vendor default path " .. name)
        local original = root .. "/" .. name
        local unit_target = fs.basename(fs.dirname(name)):match("^(.*)%.wants$")
        if record.link then
            local target = assert(fs.realpath(original))
            assert(fs.readlink(original) == record.link and is_under(target, root) and fs.is_file(target),
                "Vendor link differs from its origin record: " .. name)
            if name:sub(1, 21) == "usr/lib/systemd/user/" and unit_target then
                add_wants(wants_by_target, unit_target, fs.basename(name))
            else
                assert(name == "usr/share/fontconfig/conf.default/50-tamlinux.conf",
                    "Vendor link needs a placement rule: " .. name)
                put(stage .. "/" .. name, read(target))
            end
        else
            local info = fs.lstat(original)
            assert(info and info.is_file, "Vendor default must be a regular file: " .. name)
            local data = read(original)
            assert(sha256.hex(data) == record.sha256 and ("%04o"):format(info.perm) == record.mode,
                "Vendor default differs from its origin record: " .. name)
            put(stage .. "/" .. name, data, info.perm)
        end
    end
end

local function install_session_defaults(private, staged_share)
    local bash = private .. "/defaults/home/.config/bash/tamlinux"
    copy_tree(staged_share .. "/user-defaults/bash", bash)
    write(bash .. "/env", "# Tamlinux commands use /etc/profile.d/tamlinux.sh.\n")
    put(private .. "/defaults/home/.config/autostart/org.fcitx.Fcitx5.desktop",
        "[Desktop Entry]\nType=Application\nName=Fcitx 5\nHidden=true\n")
end

-- The graphical session (D303) may come from tam-stem (older pins) or tam-twig.
function M.has_session(stage, current)
    return fs.is_file(stage .. (current or M.current) .. "/share/tamlinux/session/tam-pane.desktop")
end

-- Places the session entry, its defaults and the capture portal from the
-- component tree that installs share/tamlinux/session.
function M.install_session(stage, current)
    current = current or M.current
    local share = current .. "/share/tamlinux"
    local private = stage .. current
    local staged_share = stage .. share
    local usr = stage .. "/usr"
    local session = staged_share .. "/session"
    put(usr .. "/share/wayland-sessions/tam-pane.desktop",
        replace(read(session .. "/tam-pane.desktop"), M.current, current))
    if fs.is_file(session .. "/tam-last.desktop") then
        put(usr .. "/share/applications/tamlinux/tam-last.desktop", read(session .. "/tam-last.desktop"))
    end
    local config = private .. "/defaults/home/.config"
    put(config .. "/tamlinux/session/tam-pane.lua",
        -- A copy in ~/.local comes first, as programs in ~/.local/bin do.
        ('local path = tp.home .. "/.local/share/tamlinux/session/tam-pane.lua"\n'
        .. 'local code = tp.read_file(path)\n'
        .. 'if not code then\n'
        .. '  path = "%s/session/tam-pane.lua"\n'
        .. '  code = assert(tp.read_file(path))\n'
        .. 'end\n'
        .. 'assert(load(code, "@" .. path, "t"))()\n'):format(share))
    move_tree(private .. "/share/xdg-desktop-portal", usr .. "/share/xdg-desktop-portal")
    put(config .. "/tamlinux/menu/default.jsonc", read(staged_share .. "/menu/default.jsonc"))
end

-- After every component's units are adopted into the merged stage.
function M.finish_session_units(stage)
    local units = stage .. "/usr/lib/systemd/user"
    if fs.is_file(units .. "/tam-pane-session.target") then
        put(units .. "/tam-bt-agent.service.d/50-tamlinux-session.conf",
            "[Unit]\nPartOf=graphical-session.target\n")
    end
end

local function install_browser_defaults(config, staged_share, share)
    copy_tree(staged_share .. "/browser/extensions", config .. "/tamlinux/chromium/extensions")
    local browsers = {
        "chromium", "google-chrome", "google-chrome-beta", "google-chrome-unstable",
        "BraveSoftware/Brave-Browser", "BraveSoftware/Brave-Browser-Beta",
        "BraveSoftware/Brave-Browser-Nightly", "microsoft-edge", "microsoft-edge-dev",
    }
    local hosts = {
        { "copy_url", "tam-chromium-copy-url-host", "bgpiichlckmfanooecilcjemknkcpngb" },
        { "ytdlp", "tam-chromium-ytdlp-host", "dedjgknigfeelejglamclffonmophnfl" },
    }
    for _, browser in ipairs(browsers) do
        for _, host in ipairs(hosts) do
            local name, command, origin_id = table.unpack(host)
            local document = {
                name = "org.tamlinux." .. name,
                description = "Tamlinux Chromium native messaging endpoint",
                path = bin_link .. "/" .. command,
                type = "stdio",
                allowed_origins = { "chrome-extension://" .. origin_id .. "/" },
            }
            put(("%s/%s/NativeMessagingHosts/org.tamlinux.%s.json"):format(config, browser, name),
                json.encode(document, json_format) .. "\n")
        end
    end
    local extensions = share .. "/browser/extensions"
    put(config .. "/chromium-flags.conf",
        ("--ozone-platform=wayland\n--password-store=gnome-libsecret\n"
        .. "--enable-features=TouchpadOverscrollHistoryNavigation\n"
        .. "--load-extension=%s/copy-url,%s/yt-dlp,%s/whatsapp-slim\n"):format(extensions, extensions, extensions))
end

local function install_native(stage, current, private, native, commands)
    local usr = stage .. "/usr"
    local integration = native .. "/integration"
    local policy_name = fs.is_file(native .. "/browser_policy.lua") and "browser_policy.lua" or "browser_policy.py"
    local browser = replace(read(native .. "/theme-browser-policy"), "/usr/lib/tamlinux/" .. policy_name,
        current .. "/lib/" .. policy_name)
    put(stage .. browser_policy_exec, browser, executable_mode)
    put(commands .. "/tam-theme-set-browser-policy",
        '#!/bin/sh\nexec ' .. browser_policy_exec .. ' "$@"\n', executable_mode)
    put(private .. "/lib/" .. policy_name, read(native .. "/" .. policy_name))
    put(usr .. "/lib/tmpfiles.d/tamlinux.conf", read(integration .. "/tamlinux.conf"))
    local policy = replace(read(integration .. "/org.tamlinux.native.policy"),
        "/usr/bin/tam-theme-set-browser-policy", browser_policy_exec)
    policy = replace(policy, "/usr/lib/tamlinux/asdcontrol", "/usr/bin/asdcontrol")
    put(usr .. "/share/polkit-1/actions/org.tamlinux.native.policy", policy)
    for _, name in ipairs(assert(fs.listdir(integration))) do
        if name:sub(-5) == ".hook" then
            put(usr .. "/share/libalpm/hooks/" .. name, read(integration .. "/" .. name))
        end
    end
    assert(fs.rmtree(native))
end

-- The fonts that tam-stem supplies. libtam and tam-atom look for them in
-- /usr/share/fonts/tamlinux on every rootstock.
function M.install_fonts(stage, private)
    local font_dir = private .. "/share/fonts/truetype"
    for _, name in ipairs({ "TamlinuxIcons.ttf", "NotoEmoji-Regular.ttf" }) do
        local font = font_dir .. "/" .. name
        if fs.is_file(font) then
            put(stage .. "/usr/share/fonts/tamlinux/" .. name, read(font))
            assert(fs.unlink(font))
        end
    end
    if fs.is_dir(font_dir) and ffi.C.rmdir(font_dir) == 0 then ffi.C.rmdir(fs.dirname(font_dir)) end
end

function M.install(stage, current)
    current = current or M.current
    local share = current .. "/share/tamlinux"
    local private = stage .. current
    assert(fs.is_dir(private) and not fs.is_link(private), "Expected a staged cultivar directory at " .. private)
    local staged_share = stage .. share
    local native = staged_share .. "/native"
    local usr = stage .. "/usr"
    local units = usr .. "/lib/systemd/user"
    local sys_units = usr .. "/lib/systemd/system"
    local wants_by_target, system_wants = {}, {}
    local systemd = private .. "/share/systemd"
    if fs.is_dir(systemd .. "/user") then move_tree(systemd .. "/user", units) end
    if fs.is_dir(systemd .. "/system") then
        move_tree(systemd .. "/system", sys_units)
        for _, name in ipairs(assert(fs.listdir(sys_units))) do
            local path = sys_units .. "/" .. name
            if fs.is_file(path) then collect_wants(system_wants, path) end
        end
    end
    if fs.is_dir(systemd) then assert(ffi.C.rmdir(systemd) == 0, fs.strerror()) end
    for _, name in ipairs(fs.is_dir(units) and assert(fs.listdir(units)) or {}) do
        collect_wants(wants_by_target, units .. "/" .. name)
    end

    M.install_fonts(stage, private)

    local commands = private .. "/bin"
    for _, name in ipairs({ "tam-nut", "hi", "start", "tam-start", "tam-hardware", "tam-wipe", "tam-grow" }) do
        local path = commands .. "/" .. name
        if fs.exists(path) then assert(fs.unlink(path)) end
    end
    M.render_commands(commands, current)
    if M.has_session(stage, current) then M.install_session(stage, current) end

    copy_vendor_defaults(stage, native, wants_by_target)
    write_dropins(units, wants_by_target)
    write_dropins(sys_units, system_wants)
    put(stage .. "/etc/profile.d/tamlinux.sh", profile_script)
    put(usr .. "/lib/environment.d/10-tamlinux-path.conf", environment_d_conf)
    install_native(stage, current, private, native, commands)
    put(usr .. "/lib/issue.d/70-tamlinux.issue", read(staged_share .. "/console/welcome.issue"))

    local providers = staged_share .. "/provider-tools.json"
    local values = json.decode(read(providers))
    values.asdcontrol = "/usr/bin/asdcontrol"
    write(providers, json.encode(values, json_format) .. "\n")
    install_session_defaults(private, staged_share)

    local config = private .. "/defaults/home/.config"
    install_browser_defaults(config, staged_share, share)
end

return M
