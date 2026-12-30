local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local layout = require("tam_grow.layout")
local S = T.suite("Grow layout")

local function run(argv, opts)
    local result = P.run(argv, opts)
    T.eq(result.code, 0, result.stderr)
    return result.stdout
end

local function file(path, bytes, mode)
    run({ "mkdir", "-p", path:match("^(.*)/[^/]+$") })
    P.write(path, bytes)
    run({ "chmod", mode or "644", path })
end

S.test("the login profile offers hi at an interactive prompt when the name is free", function()
    T.with_tempdir(function(root)
        local profile, bin = root .. "/tamlinux.sh", root .. "/bin"
        file(profile, layout.profile_script)
        file(bin .. "/hi", "#!/bin/sh\n", "755")
        local function aliases(flags, path, before)
            local argv = { "/usr/bin/bash", "--norc", "--noprofile", "--posix" }
            for _, flag in ipairs(flags) do argv[#argv + 1] = flag end
            argv[#argv + 1] = (before or "") .. " . '" .. profile .. "'; alias"
            return run(argv, { env = { PATH = path or "/nonexistent", HOME = root, TERM = "dumb" }, clear_env = true })
        end
        local shown = aliases({ "-i", "-c" })
        T.contains(shown, "hi='tam hi'")
        T.contains(shown, "hello='tam hi'")
        T.contains(shown, "start='tam go'")
        T.eq(aliases({ "-c" }), "")
        T.eq(aliases({ "-i", "-c" }, bin):find("hi='tam hi'", 1, true), nil)
        T.contains(aliases({ "-i", "-c" }, nil, "alias hi='mine';"), "hi='mine'")
    end)
end)

S.test("the login profile puts ~/.local/bin first, once, wherever it was", function()
    T.with_tempdir(function(root)
        local profile = root .. "/tamlinux.sh"
        file(profile, layout.profile_script)
        local function path_after(home, start_path, repeat_source)
            local cmd = ". '" .. profile .. "'"
            if repeat_source then cmd = cmd .. "; . '" .. profile .. "'" end
            cmd = cmd .. "; printf '%s' \"$PATH\""
            return run({ "/usr/bin/bash", "--norc", "--noprofile", "--posix", "-c", cmd },
                { env = { PATH = start_path, HOME = home, TERM = "dumb" }, clear_env = true })
        end
        -- Before the folder exists, so the first program put there is found.
        local without = root .. "/no-local"
        T.eq(path_after(without, "/usr/bin:/bin"):find(without .. "/.local/bin:/usr/bin:/bin", 1, true), 1)

        local with_local = root .. "/with-local"
        local local_bin = with_local .. "/.local/bin"
        run({ "mkdir", "-p", local_bin })
        local got = path_after(with_local, "/usr/bin:/bin")
        T.eq(got:sub(1, #local_bin + 1), local_bin .. ":")
        T.eq(path_after(with_local, "/usr/bin:/bin", true), got)
        for _, start in ipairs({ "/usr/bin:" .. local_bin .. ":/bin", "/usr/bin:/bin:" .. local_bin,
            local_bin .. ":/usr/bin:/bin" }) do
            T.eq(path_after(with_local, start), got, start)
        end
    end)
end)

S.test("the user manager finds a program in ~/.local/bin before the packaged one", function()
    local generator = "/usr/lib/systemd/user-environment-generators/30-systemd-environment-d-generator"
    if P.run({ "test", "-x", generator }).code ~= 0 then T.skip("needs systemd") end
    T.with_tempdir(function(root)
        file(root .. "/environment.d/10-tamlinux-path.conf", layout.environment_d_conf)
        local out = run({ generator }, { env = { HOME = root, XDG_CONFIG_HOME = root, PATH = "/usr/bin" }, clear_env = true })
        local path = out:match("\nPATH=([^\n]*)") or out:match("^PATH=([^\n]*)")
        T.eq(path:sub(1, #root + 21), root .. "/.local/bin:/usr/bin:")
        T.contains(path, "/usr/lib/tamlinux/current/bin")
    end)
end)

S.test("the login profile greets a first login and remembers it", function()
    T.with_tempdir(function(root)
        local profile, bin = root .. "/tamlinux.sh", root .. "/bin"
        file(profile, layout.profile_script)
        file(bin .. "/tam-desktop", "#!/bin/sh\n", "755")
        for _, parent in ipairs({ "login", "sshd-session", "tmux" }) do
            run({ "ln", "-s", "/usr/bin/bash", root .. "/" .. parent })
        end
        local function greet(home, parent, flags)
            run({ "mkdir", "-p", home })
            return run({ root .. "/" .. (parent or "login"), "--norc", "--noprofile", "-c",
                "/usr/bin/bash --norc --noprofile --posix " .. (flags or "-i") .. " -c \". '" .. profile .. "'\"; :" },
                { env = { PATH = "/usr/bin:/bin:" .. bin, HOME = home, TERM = "dumb", TZ = "UTC" }, clear_env = true })
        end
        local name = run({ "id", "-un" }):match("%S+")
        local home = root .. "/new"
        local record = home .. "/.local/state/tamlinux/last_login"
        local first = greet(home)
        T.contains(first, "Hello, " .. name .. ". This is your first login on ")
        T.contains(first, "hi            take a short tour")
        T.contains(first, "exit          log out")
        T.eq(P.read(record):match("^%d+\n$") ~= nil, true)
        T.eq(run({ "stat", "-c", "%a", record }), "600\n")
        T.contains(greet(home), "Welcome back, " .. name .. ". Your last login was ")
        P.write(record, "1000000000\n")
        T.contains(greet(home), "Your last login was Sunday, September 9, 2001 at 1:46 AM.")
        P.write(record, "$(touch " .. root .. "/oops)\n")
        T.contains(greet(home), "Hello, " .. name .. ". Welcome to Tamlinux on ")
        T.eq(P.run({ "test", "-e", root .. "/oops" }).code, 1)
        T.eq(greet(home, "sshd-session"):find("tam-desktop", 1, true), nil)
        T.eq(greet(home, "tmux"), "")
        T.eq(greet(home, "login", ""), "")
        P.write(home .. "/.hushlogin", "")
        T.eq(greet(home), "")

        local known = root .. "/known"
        run({ "mkdir", "-p", known .. "/.local/state/tamlinux/tam" })
        T.contains(greet(known), "Hello, " .. name .. ". Welcome to Tamlinux on ")
        local sealed = root .. "/sealed"
        run({ "mkdir", "-m", "555", sealed })
        if run({ "id", "-u" }) ~= "0\n" then
            T.contains(greet(sealed), "Hello, " .. name .. ". Welcome to Tamlinux on ")
        end
        run({ "chmod", "755", sealed })
    end)
end)

S.test("Alpine staging selects Lua 5.5 without rewriting versioned interpreters", function()
    T.with_tempdir(function(root)
        local bin = root .. layout.current .. "/bin/launch"
        local bin55 = root .. layout.current .. "/bin/launch55"
        local bin54 = root .. layout.current .. "/bin/launch54"
        local config = root .. layout.current .. "/share/tamlinux/session/tam-pane.lua"
        file(bin, "#!/usr/bin/env lua\n", "755")
        file(bin55, "#!/usr/bin/env lua5.5\n", "755")
        file(bin54, "#!/usr/bin/env lua5.4\n", "755")
        file(config, 'tp.spawn("/usr/bin/lua owner.lua ready")\n')
        local plugin = root .. layout.current .. "/share/tamlinux/plugins/fred.clock/fetch.lua"
        file(plugin, "#!/usr/bin/lua\n", "755")
        local shell = root .. layout.current .. "/bin/theme"
        file(shell, '#!/bin/bash\nx=$(lua -E - "$y")\ny=$(lua5.5 -E - "$z")\nexec lua "$d/engine.lua" set "$@"\n', "755")
        layout.alpine_interpreters(root)
        layout.alpine_interpreters(root)
        T.eq(P.read(shell), '#!/bin/bash\nx=$(/usr/bin/lua5.5 -E - "$y")\ny=$(/usr/bin/lua5.5 -E - "$z")\nexec /usr/bin/lua5.5 "$d/engine.lua" set "$@"\n')
        T.eq(P.read(plugin), "#!/usr/bin/lua5.5\n")
        T.eq(P.read(bin), "#!/usr/bin/lua5.5\n")
        T.eq(P.read(bin55), "#!/usr/bin/lua5.5\n")
        T.eq(P.read(bin54), "#!/usr/bin/env lua5.4\n")
        T.eq(P.read(config), 'tp.spawn("/usr/bin/lua5.5 owner.lua ready")\n')
    end)
end)

S.test("Alpine staging leaves out files only systemd or pacman reads", function()
    T.with_tempdir(function(root)
        file(root .. "/usr/lib/systemd/user/tam-pane-session.target", "[Unit]\n")
        file(root .. "/usr/lib/environment.d/10-tamlinux-path.conf", "PATH=/x\n")
        file(root .. "/usr/share/libalpm/hooks/tamlinux.hook", "[Trigger]\n")
        file(root .. layout.current .. "/share/systemd/user/tam-sleep-watch.service", "[Unit]\n")
        file(root .. "/usr/lib/sysctl.d/70-tamlinux.conf", "kernel.sysrq=244\n")
        layout.drop_systemd(root)
        layout.drop_systemd(root)
        T.eq(run({ "find", root, "-type", "f", "-printf", "/%P\n" }), "/usr/lib/sysctl.d/70-tamlinux.conf\n")
    end)
end)

S.test("Void runit tam-pane-session selects lua5.5 for session-ready and launcher", function()
    T.with_tempdir(function(root)
        local bin = root .. layout.current .. "/bin"
        local launcher = [=[#!/bin/sh
config="${XDG_CONFIG_HOME:-$HOME/.config}/tamlinux/session/tam-pane.lua"
init=
if [ ! -d /run/systemd/system ]; then
  if [ -x /sbin/openrc ]; then
    init=openrc
  elif [ -x /usr/bin/runit ] || [ -d /etc/runit ]; then
    init=runit
  fi
fi
if [ -n "$init" ]; then
  export TAM_SESSION_INIT="$init"
  exec /usr/bin/dbus-run-session -- /usr/bin/lua5.5 "$session_dir/session-owner.lua" run "$compositor" -c "$config"
fi
exec /usr/bin/lua "$session_dir/session-owner.lua" run "$compositor" -c "$config"
]=]
        file(bin .. "/tam-pane-session", launcher, "755")
        layout.render_commands(bin, layout.current)
        layout.alpine_interpreters(root)
        local rendered = P.read(bin .. "/tam-pane-session")
        T.contains(rendered, '/usr/bin/lua5.5 -E "' .. layout.current .. '/lib/tamlinux/grow/main.lua" session-ready --session pane || exit $?')
        T.contains(rendered, 'elif [ -x /usr/bin/runit ] || [ -d /etc/runit ]; then')
        T.eq(rendered:find("/usr/bin/lua ", 1, true), nil)
    end)
end)

S.test("the packaged Lua launcher resolves the installed desktop battery", function()
    T.with_tempdir(function(root)
        local launcher = [=[#!/usr/bin/env lua5.5
local directory = arg[0]:match("^(.*)/[^/]+$")
local candidates = {
    os.getenv("TAMLINUX_DESKTOP_TEST") or "",
    directory and directory .. "/../../../tests/test-battery" or "",
    directory and directory .. "/../share/tamlinux/desktop/test-battery" or "",
}
for _, path in ipairs(candidates) do
    local stream = io.open(path, "r")
    if stream then
        io.write(stream:read("*a"))
        stream:close()
        os.exit(0)
    end
end
os.exit(1)
]=]
        local current = root .. "/runtime"
        local lua_bin = root .. "/lua-bin"
        file(lua_bin .. "/tam-desktop-test", launcher, "755")
        file(current .. "/share/tamlinux/desktop/test-battery", "installed battery\n")
        layout.render_commands(lua_bin, current)
        local path = lua_bin .. "/tam-desktop-test"
        local rendered = P.read(path)
        T.eq(rendered:find("../../../tests", 1, true), nil)
        T.eq(rendered:find("../share", 1, true), nil)
        T.contains(rendered, current .. "/share/tamlinux/desktop/test-battery")
        T.eq(run({ path }, { cwd = "/" }), "installed battery\n")
    end)
end)

S.test("the installed launcher guard still rejects an unknown relative data path", function()
    T.with_tempdir(function(root)
        file(root .. "/tam-desktop-test", '#!/usr/bin/env lua5.5\nprint("../share/tamlinux/unknown")\n', "755")
        local ok, message = pcall(layout.render_commands, root)
        T.eq(ok, false)
        T.contains(message, "Unmapped relative product data path in tam-desktop-test")
    end)
end)

S.test("tam-pane-session renders with Lua session-ready and rejects wait-stopped.py", function()
    T.with_tempdir(function(root)
        local bin = root .. "/bin"
        local launcher = [=[#!/bin/sh
config="${XDG_CONFIG_HOME:-$HOME/.config}/tamlinux/session/tam-pane.lua"
exec /usr/bin/python3 -I "$session_dir/session-owner.py" run "$compositor" -c "$config"
]=]
        file(bin .. "/tam-pane-session", launcher, "755")
        layout.render_commands(bin, layout.current)
        local rendered = P.read(bin .. "/tam-pane-session")
        T.contains(rendered, '/usr/bin/lua5.5 -E "' .. layout.current .. '/lib/tamlinux/grow/main.lua" session-ready --session pane || exit $?')
        T.eq(rendered:find("session_settings.py", 1, true), nil)

        local lua_bin = root .. "/lua-bin"
        local ported = launcher:gsub('/usr/bin/python3 %-I "%$session_dir/session%-owner%.py"',
            '/usr/bin/luajit "$session_dir/session-owner.lua"')
        T.contains(ported, 'session-owner.lua" run ')
        file(lua_bin .. "/tam-pane-session", ported, "755")
        layout.render_commands(lua_bin, layout.current)
        T.contains(P.read(lua_bin .. "/tam-pane-session"), "session-ready --session pane || exit $?")

        local legacy_bin = root .. "/legacy-bin"
        local legacy = [=[#!/bin/sh
/usr/bin/python3 -I "$session_dir/wait-stopped.py" || exit $?
config="${XDG_CONFIG_HOME:-$HOME/.config}/tamlinux/session/tam-pane.lua"
]=]
        file(legacy_bin .. "/tam-pane-session", legacy, "755")
        local ok, err = pcall(layout.render_commands, legacy_bin, layout.current)
        T.eq(ok, false)
        T.contains(err, "Expected a known session owner")
    end)
end)

S.test("relocating component units preserves a pre-existing target drop-in", function()
    T.with_tempdir(function(root)
        local units = root .. "/usr/lib/systemd/user/"
        local dropin = units .. "session.target.d/50-tamlinux-services.conf"
        local component = root .. layout.current .. "/share/systemd/user/agent.service"
        local unit = "[Install]\nWantedBy=ignored.target\nWantedBy=\nWantedBy=session.target\n"
        file(component, unit)
        file(dropin, "[Unit]\nWants=first.service\n")
        T.eq(layout.adopt_component_units(root), { "agent.service" })
        T.eq(P.read(units .. "agent.service"), unit)
        T.eq(P.read(dropin), "[Unit]\nWants=agent.service first.service\n")
        T.eq(P.run({ "test", "-e", component }).code, 1)
        T.eq(P.run({ "test", "-e", units .. "ignored.target.d" }).code, 1)
    end)
end)

S.test("staging rejects protected roots through a directory link", function()
    T.with_tempdir(function(root)
        run({ "ln", "-s", "/usr", root .. "/system" })
        local ok, message = pcall(layout.staging_root, layout.current, root .. "/system/new")
        T.eq(ok, false)
        T.contains(message, "outside the system installation")
        T.eq(layout.staging_root(layout.current, root .. "/new"), root .. "/new")
    end)
end)

-- D303: the graphical session may come from tam-twig rather than tam-stem.
local function session_tree(root, with_target)
    local private = root .. layout.current
    file(private .. "/share/tamlinux/session/tam-pane.desktop",
        "[Desktop Entry]\nExec=" .. layout.current .. "/bin/tam-pane-session\n")
    file(private .. "/share/tamlinux/session/tam-last.desktop", "[Desktop Entry]\nName=tam-last\n")
    file(private .. "/share/tamlinux/menu/default.jsonc", "{}\n")
    file(private .. "/share/xdg-desktop-portal/portals/tamlinux.portal", "[portal]\n")
    if with_target then
        file(private .. "/share/systemd/user/tam-pane-session.target", "[Unit]\nDescription=session\n")
    end
end

local function listing(root)
    local out = {}
    for path in run({ "find", root, "-type", "f" }):gmatch("[^\n]+") do
        out[#out + 1] = path:sub(#root + 2) .. "=" .. P.read(path)
    end
    table.sort(out)
    return table.concat(out, "\n")
end

S.test("a component tree without the session is left alone", function()
    T.with_tempdir(function(root)
        file(root .. layout.current .. "/bin/tam-dock", "\127ELF", "755")
        T.eq(layout.has_session(root), false)
        session_tree(root, true)
        T.eq(layout.has_session(root), true)
    end)
end)

S.test("the session from a tam-twig tree places expected files without session_settings.py", function()
    T.with_tempdir(function(root)
        local lua_root = root .. "/lua"
        session_tree(lua_root, true)
        layout.install_session(lua_root)
        local result = listing(lua_root)
        T.contains(result, "usr/share/wayland-sessions/tam-pane.desktop=")
        T.contains(result, "usr/share/applications/tamlinux/tam-last.desktop=")
        T.contains(result, "usr/share/xdg-desktop-portal/portals/tamlinux.portal=")
        T.contains(result, ".config/tamlinux/menu/default.jsonc={}")
        T.contains(result, ".config/tamlinux/session/tam-pane.lua=")
        T.eq(result:find(".config/uwsm/", 1, true), nil)
        T.eq(result:find("session_settings.py", 1, true), nil)
    end)
end)

S.test("the tam-bt-agent session drop-in follows the merged session target", function()
    T.with_tempdir(function(root)
        local units = root .. "/usr/lib/systemd/user/"
        layout.finish_session_units(root)
        T.eq(P.run({ "test", "-e", units .. "tam-bt-agent.service.d" }).code, 1)
        file(units .. "tam-pane-session.target", "[Unit]\n")
        layout.finish_session_units(root)
        T.eq(P.read(units .. "tam-bt-agent.service.d/50-tamlinux-session.conf"),
            "[Unit]\nPartOf=graphical-session.target\n")
    end)
end)

S.test("the login profile starts tam-balm on a local console login when installed", function()
    T.with_tempdir(function(root)
        local share, bin = root .. "/share/tam-balm", root .. "/bin"
        local hook = share .. "/at-login.sh"
        local balm = bin .. "/tam-balm"
        file(hook, P.read("../tam-balm/config/at-login.sh"))
        file(balm, "#!/bin/sh\n[ \"$1\" = --login ] || exit 2\necho balm-started\n", "755")
        file(bin .. "/tam-clam", "#!/bin/sh\nexit 0\n", "755")
        file(bin .. "/tty", "#!/bin/sh\necho \"${FAKE_TTY:-/dev/tty1}\"\n", "755")
        file(bin .. "/id", "#!/bin/sh\necho \"${FAKE_UID:-1000}\"\n", "755")
        for _, cmd in ipairs({ "rm", "grep" }) do
            run({ "ln", "-s", run({ "which", cmd }):match("%S+"), bin .. "/" .. cmd })
        end
        local profile = root .. "/tamlinux.sh"
        local script = layout.profile_script
            :gsub("/usr/lib/tamlinux/current/share/tam%-balm", share)
            :gsub("/usr/lib/tamlinux/current/bin/tam%-balm", balm)
            :gsub("/usr/lib/tamlinux/current/bin", root .. "/none")
            :gsub("/usr/bin/tamlinux", root .. "/none")
        file(profile, script)
        local run_dir = root .. "/run"
        run({ "mkdir", "-p", run_dir })
        local function login_out(extra_env, argv0)
            local env = {
                PATH = bin,
                HOME = root,
                TERM = "dumb",
                XDG_RUNTIME_DIR = run_dir,
            }
            for k, v in pairs(extra_env or {}) do env[k] = v end
            local body = (argv0 and ("BASH_ARGV0=" .. argv0 .. "; ") or "") ..
                ". '" .. profile .. "'"
            return run({ "/usr/bin/bash", "--norc", "--noprofile", "--posix", "-i", "-c", body },
                { env = env, clear_env = true })
        end
        -- Ordinary local console login starts tam-balm --login.
        T.contains(login_out({}, "-sh"), "balm-started")
        -- Non-login interactive shell does not start tam-balm.
        T.eq(login_out({}, "sh"):find("balm-started", 1, true), nil)
        -- SSH and root logins stay in the login shell.
        T.eq(login_out({ SSH_CONNECTION = "1 2 3 4" }, "-sh"):find("balm-started", 1, true), nil)
        T.eq(login_out({ FAKE_UID = "0" }, "-sh"):find("balm-started", 1, true), nil)
        -- Opt-out stays in the login shell.
        file(root .. "/.config/tam-balm/no-autostart", "")
        T.eq(login_out({}, "-sh"):find("balm-started", 1, true), nil)
        run({ "rm", root .. "/.config/tam-balm/no-autostart" })
        -- Missing tam-clam reports and stays in the login shell.
        run({ "rm", bin .. "/tam-clam" })
        T.contains(login_out({}, "-sh"), "tam-clam is unavailable")
    end)
end)

S.test("the fonts tam-stem supplies move to the system font folder", function()
    T.with_tempdir(function(stage)
        local private = stage .. layout.current
        local names = { "TamlinuxIcons.ttf", "NotoEmoji-Regular.ttf" }
        for _, name in ipairs(names) do
            file(private .. "/share/fonts/truetype/" .. name, name .. "\0bytes")
        end
        layout.install_fonts(stage, private)
        for _, name in ipairs(names) do
            local installed = stage .. "/usr/share/fonts/tamlinux/" .. name
            T.eq(P.read(installed), name .. "\0bytes")
            T.eq(run({ "stat", "-c", "%a", installed }), "644\n")
        end
        T.eq(P.run({ "test", "-e", private .. "/share/fonts" }).code, 1)
        -- A tam-stem without fonts is not an error.
        layout.install_fonts(stage, private)
    end)
end)

return S
