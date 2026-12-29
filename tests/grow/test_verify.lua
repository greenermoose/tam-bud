local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local sha256 = require("tam.sha256")
local files = require("tam_grow.files")
local manifest = require("tam_grow.manifest")
local transaction = require("tam_grow.transaction")
local verify = require("tam_grow.verify")
local S = T.suite("Grow verify")

local function run(argv, opts)
    local r = P.run(argv, opts)
    T.eq(r.code, 0, r.stderr)
    return r.stdout
end
local function file(path, data, mode)
    run({ "mkdir", "-p", path:match("^(.*)/[^/]+$") })
    P.write(path, data)
    run({ "chmod", mode or "644", path })
end

local function activate(root, stage)
    local manifest_path = stage .. "/manifest.json"
    files.write_json(manifest_path, { version = "0.8.0", files = manifest.inventory(stage .. "/payload") })
    local digest = assert(sha256.file(manifest_path))
    local install = transaction.new(root)
    install:locked(function()
        install:retain(stage, digest)
        install:start(nil, digest)
    end)
end

local function installation(fn)
    T.with_tempdir(function(dir)
        local root, stage = dir .. "/root", dir .. "/stage"
        run({ "mkdir", root })
        local payload = manifest.payload_current
        local stage_root = stage .. "/payload/" .. payload
        file(stage_root .. "/bin/tam", "#!/bin/sh\n", "755")
        file(stage_root .. "/bin/tam-last", "#!/bin/sh\n", "755")
        file(stage_root .. "/bin/tam-launch-terminal", "#!/bin/sh\n", "755")
        file(stage_root .. "/VERSION", "0.8.0\n")
        file(stage_root .. "/share/tamlinux/version-notes.txt", "Tamlinux 0.8.0 version notes\n\n- fix\n")
        activate(root, stage)
        file(root .. "/usr/share/icons/default/index.theme", "[Icon Theme]\nInherits=Adwaita\n")
        file(root .. "/usr/share/icons/Adwaita/cursors/left_ptr", "cursor")
        file(root .. "/usr/bin/chromium", "#!/bin/sh\n", "755")
        fn(root, root .. "/" .. payload, dir)
    end)
end

S.test("intact installation", function()
    installation(function(root) T.eq(verify.verify_root(root, false), {}) end)
end)

local function broken(name, expected, mutation)
    S.test(name, function()
        installation(function(root, payload)
            mutation(root, payload)
            local problems = verify.verify_root(root, false)
            T.contains(table.concat(problems, "\n"), expected)
        end)
    end)
end

broken("missing cursor", "cursor", function(root)
    assert(os.remove(root .. "/usr/share/icons/Adwaita/cursors/left_ptr"))
end)
broken("incorrect version notes header", "version notes header", function(_, payload)
    P.write(payload .. "/share/tamlinux/version-notes.txt", "Tamlinux 0.8.0\n\n- missing words\n")
end)
broken("component list for another version", "component list is for 0.7.0", function(_, payload)
    P.write(payload .. "/share/tamlinux/components.json", '{"version":"0.7.0","components":[]}')
end)
broken("missing terminal binary", "tam-last", function(_, payload)
    assert(os.remove(payload .. "/bin/tam-last"))
end)
broken("missing browser", "chromium", function(root)
    assert(os.remove(root .. "/usr/bin/chromium"))
end)
broken("unreadable installed file", "unreadable", function(_, payload)
    run({ "chmod", "000", payload .. "/bin/tam" })
end)

S.test("Alpine checks the OpenRC session files instead of a systemd target", function()
    installation(function(root, payload)
        file(root .. "/usr/lib/os-release", "ID=alpine\n")
        local system = transaction.new(root)
        T.eq(verify.session_problems(system), {})
        file(payload .. "/share/tamlinux/session/session-owner.lua", "\n")
        T.contains(table.concat(verify.session_problems(system), "\n"), "missing native session executable")
        local problems = table.concat(verify.session_problems(system), "\n")
        T.contains(problems, "bin/tam-file-portal-picker")
        T.not_contains(problems, "tam-input")
        T.contains(problems, "portals/tamlinux.portal")
        T.contains(problems, "tam-pane-portals.conf")
    end)
end)

S.test("Void checks the runit session files instead of a systemd target", function()
    installation(function(root, payload)
        file(root .. "/usr/lib/os-release", 'ID="void"\n')
        local system = transaction.new(root)
        T.eq(verify.session_problems(system), {})
        file(payload .. "/share/tamlinux/session/session-owner.lua", "\n")
        T.contains(table.concat(verify.session_problems(system), "\n"), "missing native session executable")
        local problems = table.concat(verify.session_problems(system), "\n")
        T.contains(problems, "bin/tam-file-portal-picker")
        T.not_contains(problems, "tam-input")
        T.contains(problems, "portals/tamlinux.portal")
        T.contains(problems, "tam-pane-portals.conf")
    end)
end)

S.test("Gentoo checks the OpenRC session files instead of a systemd target", function()
    installation(function(root, payload)
        file(root .. "/usr/lib/os-release", "ID='gentoo'\n")
        local system = transaction.new(root)
        T.eq(verify.session_problems(system), {})
        file(payload .. "/share/tamlinux/session/session-owner.lua", "\n")
        T.contains(table.concat(verify.session_problems(system), "\n"), "missing native session executable")
        local problems = table.concat(verify.session_problems(system), "\n")
        T.not_contains(problems, "tam-file-portal-picker")
    end)
end)

S.test("man lookup with a login profile and no MANPATH", function()
    if P.run({ "which", "man" }).code ~= 0 or P.run({ "test", "-f", "/etc/profile" }).code ~= 0 then
        T.skip("requires man-db and /etc/profile")
    end
    installation(function(root, payload, dir)
        file(payload .. "/share/man/man1/tam-journal.1", ".TH TAM-JOURNAL 1\n.SH NAME\ntam-journal \\- open journal\n")
        local profile = root .. "/etc/profile.d/tamlinux.sh"
        local bin = payload .. "/bin"
        file(profile, ([[
if [ -d "%s" ]; then
  PATH="${PATH:+$PATH:}%s"
  export PATH
fi
]]):format(bin, bin))
        T.eq(verify.verify_root(root, false), {})
        local result = run({ "/usr/bin/bash", "-l", "-c",
            '. /etc/profile; . "$1"; unset MANPATH; test -z "${MANPATH:-}" && man -w tam-journal && man -w pacman && man -w 2 open',
            "test", profile }, { clear_env = true, env = { HOME = dir }, timeout = 10 })
        local lines = {}
        for line in result:gmatch("[^\n]+") do
            local trimmed = line:match("^%s*(.-)%s*$")
            if trimmed ~= "" then lines[#lines + 1] = trimmed end
        end
        T.eq(#lines, 3, table.concat(lines, "\n"))
        T.match(lines[1], "/share/man/man1/tam%-journal%.1$")
        T.contains(lines[2], "/man8/pacman.8")
        T.contains(lines[3], "/man2/open.2")
    end)
end)

S.test("every rootstock needs a browser", function()
    T.with_tempdir(function(root)
        file(root .. "/usr/lib/os-release", "ID=gentoo\n")
        T.eq(#verify.browser_problems(root), 1)
        file(root .. "/usr/lib/os-release", "ID=arch\n")
        T.eq(#verify.browser_problems(root), 1)
    end)
end)

return S
