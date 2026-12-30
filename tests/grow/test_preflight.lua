local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;tools/lib/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path
local json = require("tam.json")
local sha256 = require("tam.sha256")
local build = require("tam_grow.build")
local chop = require("tam_grow.chop")
local files = require("tam_grow.files")
local manifest = require("tam_grow.manifest")
local preflight = require("tam_grow.preflight")
local S = T.suite("Grow preflight")

local function good(r)
    T.eq(r.code, 0, r.stderr)
    return r.stdout
end
local function cmd(argv, opts) return good(P.run(argv, opts)) end
local function file(path, text, mode)
    cmd({ "mkdir", "-p", path:match("^(.*)/[^/]+$") })
    P.write(path, text)
    cmd({ "chmod", mode or "644", path })
end
local function exists(path) return P.run({ "test", "-e", path }).code == 0 end
local function package_name(spec) return spec:match("^([^>=]+)") end

local function seal(stage, data)
    local receipt = {}
    for k, v in pairs(data) do receipt[k] = v end
    receipt.files = manifest.inventory(stage .. "/payload")
    local path = stage .. "/manifest.json"
    files.write_json(path, receipt)
    return assert(sha256.file(path))
end

local function fixture(fn)
    if not exists("/usr/bin/pacman") then T.skip("requires native Pacman") end
    T.with_tempdir(function(root)
        local f = { root = root, release = root .. "/usr/lib/os-release", db = root .. "/var/lib/pacman/local" }
        file(f.release, "ID=arch\n")
        file(f.db .. "/ALPM_DB_VERSION", "9\n")
        function f.package(name, version, paths)
            local entry = f.db .. "/" .. name .. "-" .. version
            file(entry .. "/desc", ("%%NAME%%\n%s\n\n%%VERSION%%\n%s\n\n"):format(name, version))
            file(entry .. "/files", "%FILES%\n" .. table.concat(paths or {}, "\n") .. "\n\n")
        end
        function f.runtime()
            return preflight.runtime_problems(root)
        end
        function f.owned(...)
            local ok, result = pcall(preflight.ownership_problems, root, { ... })
            if ok then return result end
            return { error = tostring(result) }
        end
        function f.install(action, ...)
            return P.run({ (arg and arg[-1]) or "lua5.5", "-E", "grow/main.lua", "transaction", action, "--root", root, ... })
        end
        fn(f)
    end)
end

S.test("only the clean Chromium profile replaces the GTK portal requirement", function()
    fixture(function(f)
        local packages = { "chromium", "xdg-desktop-portal-gtk" }
        T.eq(preflight.missing_pacman_packages(f.root, nil, packages), packages)
        file(f.root .. "/usr/share/chromium-tamlinux/profile", "native\n")
        T.eq(preflight.missing_pacman_packages(f.root, nil, packages), { "chromium-tamlinux" })
        f.package("chromium-tamlinux", "1-1")
        T.eq(preflight.missing_pacman_packages(f.root, nil, packages), {})
        T.not_contains(f.runtime(), "missing Arch package dependency: xdg-desktop-portal-gtk")
    end)
end)

local function plist_doc(body)
    return '<?xml version="1.0" encoding="UTF-8"?>\n'
        .. '<!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        .. '<plist version="1.0">\n' .. body .. '\n</plist>\n'
end

local function make_void_root(root, pkgdb_body, files_plists)
    file(root .. "/usr/lib/os-release", 'ID="void"\r\nPRETTY_NAME="Void Linux"\r\n')
    for _, path in ipairs({
        "usr/bin/xbps-install", "usr/bin/xbps-query", "usr/bin/runit", "usr/bin/sv",
        "etc/sv/dbus/run", "etc/sv/elogind/run", "etc/sv/polkitd/run", "etc/sv/NetworkManager/run",
        "usr/bin/dbus-run-session", "usr/bin/loginctl", "usr/bin/lua5.5",
        "usr/libexec/xdg-desktop-portal",
    }) do
        file(root .. "/" .. path, "#!/bin/sh\n", "755")
    end
    for _, path in ipairs({
        "usr/share/icons/Adwaita/cursors/left_ptr",
        "usr/share/fonts/noto/NotoSans-Regular.ttf",
        "usr/share/fonts/noto/NotoSansMono-Regular.ttf",
        "usr/share/fonts/NerdFonts/ttf/symbols/SymbolsNerdFontMono-Regular.ttf",
    }) do
        file(root .. "/" .. path, "data\n", "644")
    end
    file(root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc(pkgdb_body or "<dict/>"))
    for pkg, body in pairs(files_plists or {}) do
        file(root .. "/var/db/xbps/." .. pkg .. "-files.plist", plist_doc(body))
    end
end

S.test("Void asks for no GTK portal", function()
    T.with_tempdir(function(root)
        make_void_root(root)
        T.not_contains(table.concat(preflight.runtime_problems(root), "\n"), "xdg-desktop-portal")
    end)
end)

S.test("Alpine accepts the Chromium repack in place of the stock package", function()
    T.with_tempdir(function(root)
        file(root .. "/lib/apk/db/installed", "P:chromium-common\n\n")
        T.eq(preflight.missing_apk_packages(root, { "chromium" }), { "chromium" })
        file(root .. "/lib/apk/db/installed", "P:chromium-tamlinux\n\n")
        T.eq(preflight.missing_apk_packages(root, { "chromium", "jq" }), { "jq" })
    end)
end)

S.test("Void keeps unsupported actions blocked and never suggests pacman", function()
    T.with_tempdir(function(root)
        file(root .. "/usr/lib/os-release", 'ID="void"\r\nPRETTY_NAME="Void Linux"\r\n')
        T.eq(preflight.detect_rootstock(root), "void-runit")
        T.eq(preflight.lua_command(root), "/usr/bin/lua5.5")
        local problems = table.concat(preflight.runtime_problems(root), "\n")
        T.contains(problems, "missing Void executable /usr/libexec/xdg-desktop-portal")
        T.contains(problems, "missing Void executable /usr/bin/lua5.5")
        T.contains(problems, "missing Void file /usr/share/fonts/noto/NotoSansMono-Regular.ttf")
        T.contains(problems, "missing Void file /usr/share/fonts/noto/NotoSans-Regular.ttf")
        T.contains(problems, "missing Void file /usr/share/fonts/NerdFonts/ttf/symbols/SymbolsNerdFontMono-Regular.ttf")
        T.contains(problems, "cannot read the local XBPS database")
        for _, action in ipairs({ "chop", "pack-media", "serve" }) do
            local result = P.run({ (arg and arg[-1]) or "lua5.5", "-E", "grow/main.lua", action, "--root", root })
            T.eq(result.code, 1, action .. ": " .. result.stdout .. result.stderr)
            T.contains(result.stderr, preflight.void_pending)
            T.not_contains(result.stdout .. result.stderr, "pacman -S")
            T.not_contains(result.stdout, "Arch packages:")
            T.not_contains(result.stdout, "Proceed with Tamlinux installation?")
        end
    end)
end)

S.test("Void runit service commands enable only missing services", function()
    T.with_tempdir(function(root)
        file(root .. "/etc/sv/udevd/run", "#!/bin/sh\n", "755")
        for _, s in ipairs({ "dbus", "elogind", "polkitd", "NetworkManager" }) do
            file(root .. "/etc/sv/" .. s .. "/run", "#!/bin/sh\n", "755")
        end
        T.eq(preflight.runit_service_commands(root), {
            "ln -s /etc/sv/udevd /var/service/",
            "ln -s /etc/sv/dbus /var/service/",
            "ln -s /etc/sv/elogind /var/service/",
            "ln -s /etc/sv/polkitd /var/service/",
            "ln -s /etc/sv/chronyd /var/service/",
        })
        cmd({ "mkdir", "-p", root .. "/var/service" })
        cmd({ "ln", "-s", "/etc/sv/udevd", root .. "/var/service/udevd" })
        cmd({ "ln", "-s", "/etc/sv/dbus", root .. "/var/service/dbus" })
        T.eq(preflight.runit_service_commands(root), {
            "ln -s /etc/sv/elogind /var/service/",
            "ln -s /etc/sv/polkitd /var/service/",
            "ln -s /etc/sv/chronyd /var/service/",
        })
        -- Another program that sets the clock is left alone.
        cmd({ "ln", "-s", "/etc/sv/isc-ntpd", root .. "/var/service/isc-ntpd" })
        T.eq(#preflight.runit_service_commands(root), 2)
    end)
end)

S.test("Void network handover undo restores the links it found", function()
    local nm = "ln -s /etc/sv/NetworkManager /var/service/"
    local unnm = "rm -f /var/service/NetworkManager"
    local cases = {
        { name = "neither", links = {}, apply = { nm }, revert = { unnm } },
        { name = "dhcpcd", links = { dhcpcd = "/etc/sv/dhcpcd" },
            apply = { "rm -f /var/service/dhcpcd", nm },
            revert = { unnm, "ln -s /etc/sv/dhcpcd /var/service/dhcpcd" } },
        { name = "wpa", links = { wpa_supplicant = "/etc/sv/wpa_supplicant" },
            apply = { "rm -f /var/service/wpa_supplicant", nm },
            revert = { unnm, "ln -s /etc/sv/wpa_supplicant /var/service/wpa_supplicant" } },
        { name = "both", links = { dhcpcd = "/etc/sv/dhcpcd", wpa_supplicant = "/etc/sv/wpa_supplicant" },
            apply = { "rm -f /var/service/dhcpcd /var/service/wpa_supplicant", nm },
            revert = { unnm, "ln -s /etc/sv/dhcpcd /var/service/dhcpcd",
                "ln -s /etc/sv/wpa_supplicant /var/service/wpa_supplicant" } },
        { name = "custom target", links = { dhcpcd = "/etc/sv/dhcpcd-eth0" },
            apply = { "rm -f /var/service/dhcpcd", nm },
            revert = { unnm, "ln -s /etc/sv/dhcpcd-eth0 /var/service/dhcpcd" } },
        { name = "existing NetworkManager", links = { NetworkManager = "/etc/sv/NetworkManager",
            dhcpcd = "/etc/sv/dhcpcd" }, apply = {}, revert = {} },
    }
    for _, case in ipairs(cases) do
        T.with_tempdir(function(root)
            cmd({ "mkdir", "-p", root .. "/var/service" })
            for service, target in pairs(case.links) do
                cmd({ "ln", "-s", target, root .. "/var/service/" .. service })
            end
            local apply, revert = preflight.runit_network_commands(root)
            T.eq(apply, case.apply, case.name)
            T.eq(revert, case.revert, case.name)
            for _, line in ipairs(apply) do T.not_contains(line, "dbus", case.name) end
        end)
    end
end)

S.test("Void network handover stops when a service entry is not a plain link", function()
    T.with_tempdir(function(root)
        cmd({ "mkdir", "-p", root .. "/var/service/dhcpcd" })
        local apply, reason = preflight.runit_network_commands(root)
        T.eq(apply, nil)
        T.contains(reason, "/var/service/dhcpcd")
    end)
    T.with_tempdir(function(root)
        cmd({ "mkdir", "-p", root .. "/var/service" })
        cmd({ "ln", "-s", "/etc/sv/wpa supplicant", root .. "/var/service/wpa_supplicant" })
        T.eq((preflight.runit_network_commands(root)), nil)
    end)
end)

S.test("Void build preflight checks lua5.5, diffutils cmp, and xbps package hints", function()
    local problems = preflight.build_problems({ PATH = "/does-not-exist" }, "void-runit")
    T.contains(problems, "cc (xbps package: gcc)")
    T.contains(problems, "lua5.5 (xbps package: lua55)")
    T.contains(problems, "cmp (xbps package: diffutils)")
    T.contains(problems, "pkg-config (xbps package: pkgconf)")
end)

S.test("Void XBPS queries target pkgdb, files, conf_files, links, alternatives, and metapackages", function()
    T.with_tempdir(function(root)
        local pkgdb = [[
<dict>
  <key>_XBPS_ALTERNATIVES_</key>
  <dict>
    <key>sh</key>
    <array>
      <string>dash</string>
      <string>bash</string>
    </array>
    <key>lua</key>
    <array>
      <string>lua55</string>
    </array>
  </dict>
  <key>base-files</key>
  <dict>
    <key>pkgname</key><string>base-files</string>
    <key>state</key><string>installed</string>
  </dict>
  <key>dash</key>
  <dict>
    <key>pkgname</key><string>dash</string>
    <key>state</key><string>installed</string>
    <key>alternatives</key>
    <dict>
      <key>sh</key>
      <array>
        <string>sh:/usr/bin/dash</string>
        <string>/usr/share/man/man1/sh.1:/usr/share/man/man1/dash.1</string>
      </array>
    </dict>
  </dict>
  <key>bash</key>
  <dict>
    <key>pkgname</key><string>bash</string>
    <key>state</key><string>installed</string>
    <key>installed_size</key><integer>1024</integer>
    <key>alternatives</key>
    <dict>
      <key>sh</key>
      <array>
        <string>sh:/usr/bin/bash</string>
      </array>
    </dict>
  </dict>
  <key>lua55</key>
  <dict>
    <key>pkgname</key><string>lua55</string>
    <key>state</key><string>installed</string>
    <key>installed_size</key><integer>2048</integer>
    <key>alternatives</key>
    <dict>
      <key>lua</key>
      <array>
        <string>lua:/usr/bin/lua5.5</string>
      </array>
    </dict>
  </dict>
  <key>linux-headers</key>
  <dict>
    <key>pkgname</key><string>linux-headers</string>
    <key>state</key><string>installed</string>
    <key>installed_size</key><integer>0</integer>
  </dict>
  <key>half-pkg</key>
  <dict>
    <key>pkgname</key><string>half-pkg</string>
    <key>state</key><string>unpacked</string>
  </dict>
</dict>
]]
        local files_plists = {
            ["base-files"] = [[
<dict>
  <key>dirs</key>
  <array>
    <dict><key>file</key><string>/usr/bin</string></dict>
    <dict><key>file</key><string>/etc</string></dict>
  </array>
  <key>files</key>
  <array>
    <dict><key>file</key><string>/usr/bin/void-tool</string></dict>
  </array>
  <key>conf_files</key>
  <array>
    <dict><key>file</key><string>/etc/issue</string></dict>
  </array>
  <key>links</key>
  <array>
    <dict><key>file</key><string>/bin</string><key>target</key><string>/usr/bin</string></dict>
  </array>
</dict>
]],
            dash = [[
<dict>
  <key>files</key>
  <array>
    <dict><key>file</key><string>/usr/bin/dash</string></dict>
  </array>
</dict>
]],
            bash = [[
<dict>
  <key>files</key>
  <array>
    <dict><key>file</key><string>/usr/bin/bash</string></dict>
  </array>
</dict>
]],
            lua55 = [[
<dict>
  <key>files</key>
  <array>
    <dict><key>file</key><string>/usr/bin/lua5.5</string></dict>
  </array>
</dict>
]],
        }
        make_void_root(root, pkgdb, files_plists)
        T.eq(preflight.runit_problems(root), {})
        T.eq(preflight.missing_xbps_packages(root, {
            "base-files", "dash", "linux-headers", "half-pkg", "missing-pkg",
        }), { "half-pkg", "missing-pkg" })
        local ok_alt, err_alt = pcall(preflight.missing_xbps_packages, root, { "_XBPS_ALTERNATIVES_" })
        T.eq(ok_alt, false)
        T.contains(tostring(err_alt), "invalid xbps package name")

        T.eq(preflight.ownership_problems(root, {
            "usr/bin/void-tool",
            "etc/issue",
            "bin",
            "usr/bin/sh",
            "usr/share/man/man1/sh.1",
            "usr/bin/lua",
            "usr/bin",
            "usr/bin/tam",
        }), {
            "source destination /bin is owned by xbps package base-files",
            "source destination /etc/issue is owned by xbps package base-files",
            "source destination /usr/bin/lua is owned by xbps package lua55",
            "source destination /usr/bin/sh is owned by xbps package dash",
            "source destination /usr/bin/void-tool is owned by xbps package base-files",
            "source destination /usr/share/man/man1/sh.1 is owned by xbps package dash",
        })
    end)
end)

S.test("Void XBPS database fails closed on missing, unreadable, or malformed metadata", function()
    local cases = {
        { name = "empty pkgdb", pkgdb = "" },
        { name = "truncated XML", pkgdb = "<plist version=\"1.0\"><dict><key>a</key>" },
        { name = "non-dict root", pkgdb = plist_doc("<array><string>bad</string></array>") },
        { name = "missing state", pkgdb = plist_doc("<dict><key>foo</key><dict><key>pkgname</key><string>foo</string></dict></dict>") },
        { name = "mismatched pkgname", pkgdb = plist_doc("<dict><key>foo</key><dict><key>pkgname</key><string>bar</string><key>state</key><string>installed</string></dict></dict>") },
        { name = "invalid alternative", pkgdb = plist_doc("<dict><key>foo</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer><key>alternatives</key><dict><key>sh</key><array><string>broken</string></array></dict></dict></dict>"), owners = true },
    }
    for _, case in ipairs(cases) do
        T.with_tempdir(function(root)
            make_void_root(root)
            P.write(root .. "/var/db/xbps/pkgdb-0.38.plist", case.pkgdb)
            local ok, err
            if case.owners then
                ok, err = pcall(preflight.ownership_problems, root, { "usr/bin/sh" })
            else
                ok, err = pcall(preflight.missing_xbps_packages, root, { "foo" })
            end
            T.eq(ok, false, case.name .. " should fail closed")
            T.contains(tostring(err), "malformed XBPS plist")
        end)
    end
    T.with_tempdir(function(root)
        make_void_root(root, "<dict><key>foo</key><dict><key>state</key><string>installed</string></dict></dict>")
        P.write(root .. "/var/db/xbps/.foo-files.plist", "<plist version=\"1.0\"><dict><key>files</key><string>not-array</string></dict></plist>")
        local ok, err = pcall(preflight.ownership_problems, root, { "usr/bin/foo" })
        T.eq(ok, false)
        T.contains(tostring(err), "malformed XBPS plist")
    end)
end)

S.test("Void preflight exercises staged roots, collisions, wrong rootstock, and planned registry", function()
    T.with_tempdir(function(tmp)
        local root = tmp .. "/void-root"
        local repo = tmp .. "/tamlinux"
        local work = tmp .. "/work"
        cmd({ "git", "init", "-q", repo })
        cmd({ "git", "-C", repo, "config", "user.email", "test@example.com" })
        cmd({ "git", "-C", repo, "config", "user.name", "Test" })
        file(repo .. "/VERSION", "0.8.9\n")
        file(repo .. "/CULTIVAR", "Bear Swamp\n")
        file(repo .. "/rootstocks.json", [[
{
  "schema": 1,
  "rootstocks": {
    "void-runit": { "status": "planned" }
  },
  "cultivars": {
    "Bear Swamp": { "rootstocks": ["arch-systemd", "alpine-openrc"] }
  }
}
]])
        file(repo .. "/dependencies.json", [[
{
  "schema": 1,
  "cultivars": {
    "Bear Swamp": {
      "rootstocks": {
        "void-runit": {
          "package_manager": "xbps",
          "groups": {
            "build_tools": ["base-devel", "diffutils", "lua55"],
            "runtime": ["runit-void", "xdg-desktop-portal"]
          }
        }
      }
    }
  }
}
]])
        file(repo .. "/components.lock", "")
        cmd({ "git", "-C", repo, "add", "VERSION", "CULTIVAR", "rootstocks.json", "dependencies.json", "components.lock" })
        cmd({ "git", "-C", repo, "commit", "-q", "-m", "void cultivar fixture" })

        -- Registry still reports void-runit as planned.
        local reg_problems = preflight.cultivar_rootstock_problems(repo, "HEAD", "void-runit")
        T.ok(#reg_problems >= 1)
        T.contains(reg_problems[1], "planned")

        -- 1. Missing packages report xbps-install -Sy.
        make_void_root(root, [[
<dict>
  <key>base-devel</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
  <key>runit-void</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
</dict>
]])
        local r_miss = P.run({ (arg and arg[-1]) or "lua5.5", "-E", "grow/main.lua", "preflight",
            "--root", root, "--cultivar-repo", repo, "--work", work })
        T.eq(r_miss.code, 1)
        T.contains(r_miss.stderr, "Missing xbps packages: diffutils lua55 xdg-desktop-portal")
        T.contains(r_miss.stderr, "xbps-install -Sy diffutils lua55 xdg-desktop-portal")

        -- 2. Stage built for wrong rootstock (arch-systemd) is refused.
        local tx = require("tam_grow.transaction")
        local ok_wrong, err_wrong = pcall(preflight.require_rootstock, root, { rootstock = "arch-systemd" })
        T.eq(ok_wrong, false)
        T.contains(tostring(err_wrong), "built for arch-systemd, but the target is void-runit")
        T.eq(pcall(preflight.require_rootstock, root, { rootstock = "void-runit" }), true)

        -- 3. Valid void-runit stage with a colliding destination is refused by XBPS ownership check.
        local stage_ok = work .. "/stages/void"
        file(stage_ok .. "/payload/etc/profile.d/tamlinux.sh", "# profile\n")
        local ok_digest = seal(stage_ok, { version = "0.8.9", rootstock = "void-runit", components = {} })
        local receipt = manifest.verified_stage(stage_ok, ok_digest)
        file(root .. "/var/db/xbps/.base-devel-files.plist", plist_doc([[
<dict>
  <key>conf_files</key>
  <array>
    <dict><key>file</key><string>/etc/profile.d/tamlinux.sh</string></dict>
  </array>
</dict>
]]))
        local system = tx.new(root)
        local ok_coll, err_coll = pcall(system.check_ownership, system, receipt.files)
        T.eq(ok_coll, false)
        T.contains(tostring(err_coll), "source destination /etc/profile.d/tamlinux.sh is owned by xbps package base-devel")

        -- 4. Clean Void stage with all declared packages installed passes ownership and package checks.
        assert(os.remove(root .. "/var/db/xbps/.base-devel-files.plist"))
        file(root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc([[
<dict>
  <key>base-devel</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
  <key>diffutils</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
  <key>lua55</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
  <key>runit-void</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
  <key>xdg-desktop-portal</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
</dict>
]]))
        T.eq(preflight.missing_xbps_packages(root, preflight.cultivar_dependencies(repo, "HEAD", "void-runit")), {})
        T.eq(pcall(system.check_ownership, system, receipt.files), true)
    end)
end)

S.test("Void XBPS ownership rejects duplicate plist keys, missing required file lists, and external symlinks", function()
    -- 1. Duplicate plist keys in file list and pkgdb fail closed.
    T.with_tempdir(function(root)
        local demo_pkgdb = [[
<dict>
  <key>demo</key>
  <dict>
    <key>pkgname</key><string>demo</string>
    <key>state</key><string>installed</string>
    <key>installed_size</key><integer>500</integer>
  </dict>
</dict>
]]
        local demo_files = [[
<dict>
  <key>files</key>
  <array>
    <dict><key>file</key><string>/usr/bin/demo</string></dict>
  </array>
</dict>
]]
        make_void_root(root, demo_pkgdb, { demo = demo_files })
        T.eq(preflight.ownership_problems(root, { "usr/bin/demo" }), {
            "source destination /usr/bin/demo is owned by xbps package demo",
        })

        -- Appending a second files key with an empty array must fail closed, not return zero problems.
        file(root .. "/var/db/xbps/.demo-files.plist", plist_doc([[
<dict>
  <key>files</key>
  <array>
    <dict><key>file</key><string>/usr/bin/demo</string></dict>
  </array>
  <key>files</key>
  <array/>
</dict>
]]))
        local ok_dup, err_dup = pcall(preflight.ownership_problems, root, { "usr/bin/demo" })
        T.eq(ok_dup, false)
        T.contains(tostring(err_dup), "duplicate key 'files'")

        -- Duplicate package key in pkgdb-0.38.plist also fails closed.
        file(root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc([[
<dict>
  <key>demo</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>500</integer></dict>
  <key>demo</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
</dict>
]]))
        local ok_dup_db, err_dup_db = pcall(preflight.missing_xbps_packages, root, { "demo" })
        T.eq(ok_dup_db, false)
        T.contains(tostring(err_dup_db), "duplicate key 'demo'")
    end)

    -- 2. Missing required file lists fail closed while legitimate fileless metapackages pass.
    T.with_tempdir(function(root)
        -- installed_size > 0 without .demo-files.plist fails closed.
        make_void_root(root, [[
<dict>
  <key>demo</key>
  <dict>
    <key>pkgname</key><string>demo</string>
    <key>state</key><string>installed</string>
    <key>installed_size</key><integer>500</integer>
  </dict>
</dict>
]])
        local ok_miss, err_miss = pcall(preflight.ownership_problems, root, { "usr/bin/demo" })
        T.eq(ok_miss, false)
        T.contains(tostring(err_miss), "missing required XBPS file list")

        -- installed_size == 0 with metafile-sha256 present requires a file list.
        file(root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc([[
<dict>
  <key>demo</key>
  <dict>
    <key>pkgname</key><string>demo</string>
    <key>state</key><string>installed</string>
    <key>installed_size</key><integer>0</integer>
    <key>metafile-sha256</key><string>deadbeef</string>
  </dict>
</dict>
]]))
        local ok_meta, err_meta = pcall(preflight.ownership_problems, root, { "usr/bin/demo" })
        T.eq(ok_meta, false)
        T.contains(tostring(err_meta), "missing required XBPS file list")

        -- installed_size == 0 with non-empty conf_files requires a file list.
        file(root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc([[
<dict>
  <key>demo</key>
  <dict>
    <key>pkgname</key><string>demo</string>
    <key>state</key><string>installed</string>
    <key>installed_size</key><integer>0</integer>
    <key>conf_files</key><array><string>/etc/demo.conf</string></array>
  </dict>
</dict>
]]))
        local ok_conf, err_conf = pcall(preflight.ownership_problems, root, { "etc/demo.conf" })
        T.eq(ok_conf, false)
        T.contains(tostring(err_conf), "missing required XBPS file list")

        -- Omitted installed_size (uncertain ownership) without file list fails closed.
        file(root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc([[
<dict>
  <key>demo</key>
  <dict>
    <key>pkgname</key><string>demo</string>
    <key>state</key><string>installed</string>
  </dict>
</dict>
]]))
        local ok_unc, err_unc = pcall(preflight.ownership_problems, root, { "usr/bin/demo" })
        T.eq(ok_unc, false)
        T.contains(tostring(err_unc), "missing required XBPS file list")

        -- Legitimate metapackage (installed_size == 0, no metafile-sha256, no conf_files) passes.
        file(root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc([[
<dict>
  <key>linux-headers</key>
  <dict>
    <key>pkgname</key><string>linux-headers</string>
    <key>state</key><string>installed</string>
    <key>installed_size</key><integer>0</integer>
  </dict>
</dict>
]]))
        T.eq(preflight.ownership_problems(root, { "usr/bin/tam" }), {})
    end)

    -- 3. Symlinks for file lists, pkgdb, or parent directories cannot escape the target root.
    T.with_tempdir(function(tmp)
        local outside = tmp .. "/outside"
        local root = tmp .. "/void-root"
        local valid_pkgdb = plist_doc([[
<dict>
  <key>demo</key>
  <dict>
    <key>pkgname</key><string>demo</string>
    <key>state</key><string>installed</string>
    <key>installed_size</key><integer>500</integer>
  </dict>
</dict>
]])
        local valid_flist = plist_doc([[
<dict>
  <key>files</key>
  <array>
    <dict><key>file</key><string>/usr/bin/demo</string></dict>
  </array>
</dict>
]])
        file(outside .. "/pkgdb-0.38.plist", valid_pkgdb)
        file(outside .. "/.demo-files.plist", valid_flist)

        -- 3a. Symlinked .demo-files.plist pointing outside target root.
        make_void_root(root)
        P.write(root .. "/var/db/xbps/pkgdb-0.38.plist", valid_pkgdb)
        cmd({ "ln", "-s", outside .. "/.demo-files.plist", root .. "/var/db/xbps/.demo-files.plist" })
        local ok_fl, err_fl = pcall(preflight.ownership_problems, root, { "usr/bin/demo" })
        T.eq(ok_fl, false)
        T.contains(tostring(err_fl), "unsafe symlink")

        -- 3b. Symlinked pkgdb-0.38.plist pointing outside target root.
        assert(os.remove(root .. "/var/db/xbps/.demo-files.plist"))
        assert(os.remove(root .. "/var/db/xbps/pkgdb-0.38.plist"))
        cmd({ "ln", "-s", outside .. "/pkgdb-0.38.plist", root .. "/var/db/xbps/pkgdb-0.38.plist" })
        local ok_db, err_db = pcall(preflight.missing_xbps_packages, root, { "demo" })
        T.eq(ok_db, false)
        T.contains(tostring(err_db), "unsafe symlink")

        -- 3c. Symlinked var/db/xbps directory pointing outside target root.
        P.remove_tree(root .. "/var/db/xbps")
        cmd({ "ln", "-s", outside, root .. "/var/db/xbps" })
        local ok_dir, err_dir = pcall(preflight.missing_xbps_packages, root, { "demo" })
        T.eq(ok_dir, false)
        T.contains(tostring(err_dir), "unsafe symlink")

        -- 3d. Symlinked var/db parent directory pointing outside target root.
        file(outside .. "/xbps/pkgdb-0.38.plist", valid_pkgdb)
        P.remove_tree(root .. "/var/db")
        cmd({ "ln", "-s", outside, root .. "/var/db" })
        local ok_pdir, err_pdir = pcall(preflight.missing_xbps_packages, root, { "demo" })
        T.eq(ok_pdir, false)
        T.contains(tostring(err_pdir), "unsafe symlink")

        -- 3e. Symlinked var top-level directory pointing outside target root.
        file(outside .. "/db/xbps/pkgdb-0.38.plist", valid_pkgdb)
        P.remove_tree(root .. "/var")
        cmd({ "ln", "-s", outside, root .. "/var" })
        local ok_var, err_var = pcall(preflight.missing_xbps_packages, root, { "demo" })
        T.eq(ok_var, false)
        T.contains(tostring(err_var), "unsafe symlink")

        -- 3f. Path-traversal package key in pkgdb fails closed.
        P.remove_tree(root .. "/var")
        file(root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc([[
<dict>
  <key>../outside</key>
  <dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
</dict>
]]))
        local ok_trav, err_trav = pcall(preflight.ownership_problems, root, { "usr/bin/demo" })
        T.eq(ok_trav, false)
        T.contains(tostring(err_trav), "invalid package entry")
    end)
end)

S.test("Void transaction install enforces rootstock, runtime, and W48 ownership checks via --plan and --root", function()
    T.with_tempdir(function(tmp)
        local fs = require("tam.posix")
        local root = tmp .. "/void-root"
        local operator = tmp .. "/operator"
        local function seed_void_runtime(r)
            make_void_root(r)
            for _, rel in ipairs({
                "usr/bin/xbps-install", "usr/bin/xbps-query", "usr/bin/runit", "usr/bin/sv",
                "etc/sv/dbus/run", "etc/sv/elogind/run", "etc/sv/polkitd/run", "etc/sv/NetworkManager/run",
                "usr/bin/dbus-run-session", "usr/bin/loginctl", "usr/bin/lua5.5",
                "usr/libexec/xdg-desktop-portal",
            }) do
                file(r .. "/" .. rel, "#!/bin/sh\n", "755")
            end
            for _, rel in ipairs({
                "usr/share/icons/Adwaita/cursors/left_ptr",
                "usr/share/fonts/noto/NotoSans-Regular.ttf",
                "usr/share/fonts/noto/NotoSansMono-Regular.ttf",
                "usr/share/fonts/NerdFonts/ttf/symbols/SymbolsNerdFontMono-Regular.ttf",
            }) do
                file(r .. "/" .. rel, "data", "644")
            end
        end
        seed_void_runtime(root)
        local canonical_root = assert(fs.realpath(root))
        local stat = assert(fs.stat(canonical_root))
        local host = cmd({ "uname", "-n" }):gsub("\n+$", "")

        local function make_plan(version, rootstock, rel, body)
            local stage = tmp .. "/stage-" .. version .. "-" .. (rootstock or "arch")
            file(stage .. "/payload/" .. rel, body)
            local digest = seal(stage, { version = version, rootstock = rootstock, components = {} })
            cmd({ "mkdir", "-p", operator })
            cmd({ "chmod", "755", operator })
            local plan_stage = operator .. "/" .. digest
            if not exists(plan_stage) then assert(os.rename(stage, plan_stage)) end
            local plan_file = operator .. "/plan-" .. digest:sub(1, 8) .. ".json"
            file(plan_file, json.encode({
                host = host,
                target = {
                    version = version,
                    components = {},
                    manifest = digest,
                    root = canonical_root,
                    rootIdentity = { stat.dev, stat.ino },
                    rollback = { kind = "clean" },
                },
            }), "644")
            return digest, plan_stage, plan_file
        end

        local lua_bin = (arg and arg[-1]) or "lua5.5"

        -- 1. Wrong rootstock refused via both --plan and --root without modifying target.
        local arch_digest, arch_stage, arch_plan = make_plan("0.8.9", "arch-systemd", "etc/profile.d/tamlinux.sh", "# arch\n")
        local r_wrong_plan = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", arch_plan })
        T.eq(r_wrong_plan.code, 1)
        T.contains(r_wrong_plan.stderr, "built for arch-systemd, but the target is void-runit")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux"), false)
        local r_wrong_root = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install",
            "--root", canonical_root, "--stage", arch_stage, "--digest", arch_digest })
        T.eq(r_wrong_root.code, 1)
        T.contains(r_wrong_root.stderr, "built for arch-systemd, but the target is void-runit")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux/active.json"), false)
        T.eq(exists(canonical_root .. "/etc/profile.d/tamlinux.sh"), false)

        -- 2. Missing required file list and duplicate plist key fail closed via --plan before creating target state dir.
        local void_digest, void_stage, void_plan = make_plan("0.8.9", "void-runit", "etc/profile.d/tamlinux.sh", "# void\n")
        P.remove_tree(canonical_root .. "/var/lib/tamlinux")
        file(canonical_root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc([[
<dict>
  <key>demo</key>
  <dict><key>pkgname</key><string>demo</string><key>state</key><string>installed</string><key>installed_size</key><integer>10</integer></dict>
</dict>
]]))
        local r_miss_plan = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", void_plan })
        T.eq(r_miss_plan.code, 1)
        T.contains(r_miss_plan.stderr, "missing required XBPS file list")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux/active.json"), false)
        T.eq(exists(canonical_root .. "/etc/profile.d/tamlinux.sh"), false)
        P.remove_tree(canonical_root .. "/var/lib/tamlinux")

        file(canonical_root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc([[
<dict>
  <key>demo</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
  <key>demo</key><dict><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
</dict>
]]))
        local r_dup_plan = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", void_plan })
        T.eq(r_dup_plan.code, 1)
        T.contains(r_dup_plan.stderr, "duplicate key")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux"), false)

        -- 3. Valid void-runit stage with colliding XBPS file refused via both --plan and --root (no active state or file written).
        file(canonical_root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc([[
<dict>
  <key>demo</key>
  <dict><key>pkgname</key><string>demo</string><key>state</key><string>installed</string><key>installed_size</key><integer>10</integer></dict>
</dict>
]]))
        file(canonical_root .. "/var/db/xbps/.demo-files.plist", plist_doc([[
<dict><key>files</key><array><dict><key>file</key><string>/etc/profile.d/tamlinux.sh</string></dict></array></dict>
]]))
        local r_col_plan = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", void_plan })
        T.eq(r_col_plan.code, 1)
        T.contains(r_col_plan.stderr, "owned by xbps package demo")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux/active.json"), false)
        T.eq(exists(canonical_root .. "/etc/profile.d/tamlinux.sh"), false)
        local r_col_root = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install",
            "--root", canonical_root, "--stage", void_stage, "--digest", void_digest })
        T.eq(r_col_root.code, 1)
        T.contains(r_col_root.stderr, "owned by xbps package demo")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux/active.json"), false)
        T.eq(exists(canonical_root .. "/etc/profile.d/tamlinux.sh"), false)

        -- 4. Clean valid void-runit target installs cleanly via --plan.
        file(canonical_root .. "/var/db/xbps/pkgdb-0.38.plist", plist_doc([[
<dict>
  <key>linux-headers</key><dict><key>pkgname</key><string>linux-headers</string><key>state</key><string>installed</string><key>installed_size</key><integer>0</integer></dict>
</dict>
]]))
        local r_ok = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", void_plan })
        T.eq(r_ok.code, 0, r_ok.stdout .. r_ok.stderr)
        T.eq(P.read(canonical_root .. "/etc/profile.d/tamlinux.sh"), "# void\n")
    end)
end)

S.test("Alpine uses the target apk records and checks OpenRC before installation", function()
    T.with_tempdir(function(root)
        file(root .. "/usr/lib/os-release", 'ID="alpine"\n')
        file(root .. "/lib/apk/db/installed", "P:busybox\nF:usr/bin\nR:foo\n\nP:dbus\n")
        T.eq(preflight.detect_rootstock(root), "alpine-openrc")
        T.eq(preflight.missing_apk_packages(root, { "dbus", "elogind", "busybox" }), { "elogind" })
        T.eq(preflight.ownership_problems(root, { "usr/bin/foo", "usr/bin/bar" }),
            { "source destination /usr/bin/foo is owned by apk package busybox" })
        T.contains(table.concat(preflight.openrc_problems(root), " "), "/etc/init.d/elogind")
        local function login() return table.concat(preflight.openrc_problems(root), " "):find("util-linux-login", 1, true) end
        file(root .. "/bin/busybox", "", "755")
        T.eq(P.run({ "ln", "-s", "busybox", root .. "/bin/login" }).code, 0)
        T.ok(login())
        T.eq(P.run({ "rm", root .. "/bin/login" }).code, 0)
        file(root .. "/bin/login", "", "755")
        T.ok(not login())
        T.eq(preflight.lua_command(root), "/usr/bin/lua5.5")
        T.eq(#preflight.openrc_service_commands(root), 5)
        file(root .. "/etc/runlevels/sysinit/udev", "")
        file(root .. "/etc/runlevels/default/dbus", "")
        T.eq(preflight.openrc_service_commands(root), {
            "rc-update add elogind default && rc-service elogind start",
            "rc-update add polkit default && rc-service polkit start",
            "rc-update add ntpd default && rc-service ntpd start",
        })
        file(root .. "/etc/runlevels/default/chronyd", "")
        T.eq(#preflight.openrc_service_commands(root), 2)
        local wpa = "rc-update add wpa_supplicant default && rc-service wpa_supplicant start"
        local manager = "rc-update add networkmanager default && rc-service networkmanager start"
        T.eq(preflight.openrc_network_commands(root), { wpa, manager })
        local interfaces = root .. "/etc/network/interfaces"
        file(interfaces, "auto lo\niface lo inet loopback\n")
        T.eq(preflight.openrc_network_commands(root), { wpa, manager })
        file(interfaces, "# wired\nauto lo\niface lo inet loopback\n\nauto eth0\niface eth0 inet dhcp\n")
        T.eq(preflight.openrc_network_commands(root), {
            wpa, "cp /etc/network/interfaces /etc/network/interfaces.before-networkmanager",
            "ifdown eth0; printf 'auto lo\\niface lo inet loopback\\n' >/etc/network/interfaces; " .. manager,
        })
        file(interfaces, "auto eth0\niface eth0 inet static\n    address 10.0.0.2/24\n")
        T.eq(preflight.openrc_network_commands(root), nil)
        file(interfaces, "auto eth0\niface eth0 inet dhcp\n    hostname lab\n")
        T.eq(preflight.openrc_network_commands(root), nil)
        file(root .. "/etc/runlevels/default/networkmanager", "")
        T.eq(preflight.openrc_network_commands(root), {})
        for _, action in ipairs({ "chop", "pack-media" }) do
            local r = P.run({ arg[-1] or "lua5.5", "-E", "grow/main.lua", action, "--root", root })
            T.eq(r.code, 1, r.stdout .. r.stderr)
            T.contains(r.stderr, preflight.alpine_pending)
            T.not_contains(r.stdout, "Arch packages:")
        end
    end)
end)

local function providers(f, skip, include_minimum)
    local packages, paths = {}, {}
    for _, entry in ipairs(preflight.runtime_commands) do
        local name, spec = entry[1], entry[2]
        if name ~= skip then packages[spec], paths["usr/bin/" .. name] = true, "755" end
    end
    for _, entry in ipairs(preflight.runtime_files) do
        packages[entry[2]], paths[entry[1]] = true, "644"
    end
    local versions = {}
    for spec in pairs(packages) do
        local name = package_name(spec)
        local minimum = spec:match(">=(.+)$")
        if minimum or not versions[name] then versions[name] = minimum or "1" end
    end
    for name, minimum in pairs(versions) do f.package(name, (include_minimum and minimum or "99") .. "-1") end
    for path, mode in pairs(paths) do
        if path:match("^lib64/") and not exists(f.root .. "/lib64") then
            cmd({ "mkdir", "-p", f.root .. "/usr/lib" })
            cmd({ "ln", "-s", "usr/lib", f.root .. "/lib64" })
        end
        file(f.root .. "/" .. path, "", mode)
    end
end

S.test("absent legacy desktop does not block runtime", function()
    fixture(function(f)
        providers(f, "jq")
        local missing = f.runtime()
        T.contains(missing, "missing Arch package dependency: jq")
        T.contains(missing, "missing native executable /usr/bin/jq (Arch package: jq)")
        f.package("jq", "1-1")
        file(f.root .. "/usr/bin/jq", "", "755")
        T.eq(f.runtime(), {})
    end)
end)

S.test("native clipboard does not require wl-clipboard", function()
    fixture(function(f)
        T.not_contains(f.runtime(), "missing Arch package dependency: wl-clipboard")
        T.not_contains(table.concat(f.runtime(), "\n"), "/usr/bin/wl-copy ")
        T.not_contains(preflight.missing_pacman_packages(f.root, "grow/arch-packages"), "wl-clipboard")
    end)
end)

S.test("tam-pane stages carry their own runtime requirements", function()
    fixture(function(f)
        providers(f)
        local stage = f.root .. "/stage"
        file(stage .. "/payload/etc/profile.d/tamlinux.sh", "# profile\n")
        local receipt = { version = "0.7.27", components = { ["tam-pane"] = "locked" } }
        local function preview()
            local digest = seal(stage, receipt)
            return f.install("preview", "--stage", stage, "--digest", digest)
        end
        receipt.native_pane = true
        good(preview())
        assert(os.remove(f.root .. "/usr/lib/libgbm.so.1"))
        T.contains(preview().stderr, "libgbm.so.1")
        file(f.root .. "/usr/lib/libgbm.so.1", "")
        good(preview())
    end)
end)

S.test("tam-pane package transition preserves other clients", function()
    local current = preflight.declared_packages("grow/arch-packages")
    T.not_contains(current, "wlroots0.20")
    for _, name in ipairs({ "mesa", "libglvnd", "libinput",
        "wayland" }) do
        T.contains(current, name)
    end
end)

S.test("staged clipboard programs must be executable", function()
    fixture(function()
        local path = manifest.payload_current .. "/bin/"
        local receipt = { components = { ["tam-twig"] = "commit" }, files = {} }
        for _, name in ipairs({ "tam-copy", "tam-paste", "wl-copy", "wl-paste" }) do
            receipt.files[path .. name] = { 493, "hash" }
        end
        T.eq(manifest.clipboard_problems(receipt), {})
        receipt.files[path .. "tam-paste"][1] = 420
        T.eq(manifest.clipboard_problems(receipt), { "tam-twig did not stage an executable tam-paste" })
    end)
end)

S.test("unsupported host", function()
    fixture(function(f)
        P.write(f.release, "ID=debian\n")
        T.contains(f.runtime()[1], "requires x86_64 Arch Linux")
    end)
end)

S.test("runtime tools require a native executable and its package", function()
    fixture(function(f)
        local declared = preflight.declared_packages("grow/arch-packages")
        local localbin = f.root .. "/home/user/.local/bin"
        for _, tool in ipairs({ "jq", "chromium" }) do
            T.contains(declared, tool)
            file(localbin .. "/" .. tool, "", "755")
            local path = "usr/bin/" .. tool
            local package = "missing Arch package dependency: " .. tool
            local native = "missing native executable /" .. path .. " (Arch package: " .. tool .. ")"
            local problems = f.runtime()
            T.contains(problems, package)
            T.contains(problems, native)
            f.package(tool, "1-1", { path })
            problems = f.runtime()
            T.not_contains(problems, package)
            T.contains(problems, native)
            file(f.root .. "/" .. path, "", "755")
            problems = f.runtime()
            T.not_contains(problems, package)
            T.not_contains(problems, native)
        end
    end)
end)

S.test("default cursor needs installed theme data", function()
    fixture(function(f)
        file(f.root .. "/usr/share/icons/default/index.theme", "[Icon Theme]\nInherits=Adwaita\n")
        f.package("default-cursors", "3-1")
        local package = "missing Arch package dependency: adwaita-cursors"
        T.contains(f.runtime(), package)
        f.package("adwaita-cursors", "51.0-1")
        local cursor = "usr/share/icons/Adwaita/cursors/left_ptr"
        local missing = "missing native file /" .. cursor .. " (Arch package: adwaita-cursors)"
        T.contains(f.runtime(), missing)
        file(f.root .. "/" .. cursor, "")
        local final = f.runtime()
        T.not_contains(final, package)
        T.not_contains(final, missing)
    end)
end)

S.test("a local override cannot satisfy a native command", function()
    fixture(function(f)
        f.package("jq", "1.7-1", { "usr/bin/jq" })
        local localbin, system = f.root .. "/home/user/.local/bin", f.root .. "/usr/bin"
        file(localbin .. "/jq", "", "755")
        cmd({ "mkdir", system })
        cmd({ "ln", "-s", localbin .. "/jq", system .. "/jq" })
        T.contains(f.runtime(), "missing native executable /usr/bin/jq (Arch package: jq)")
        file(system .. "/jq-real", "", "755")
        assert(os.remove(system .. "/jq"))
        cmd({ "ln", "-s", "jq-real", system .. "/jq" })
        T.not_contains(table.concat(f.runtime(), "\n"), "/usr/bin/jq ")
    end)
end)

S.test("unreadable package database fails closed", function()
    fixture(function(f)
        P.remove_tree(f.db)
        T.contains(f.owned("usr/bin/tam").error, "cannot read the local Pacman database")
    end)
end)

S.test("a missing destination can still be package-owned", function()
    fixture(function(f)
        f.package("tam-nut", "0.14.0-1", { "usr/bin/start" })
        T.eq(exists(f.root .. "/usr/bin/start"), false)
        T.eq(f.owned("usr/bin/start", "usr/bin/tam"),
            { "source destination /usr/bin/start is owned by Arch package tam-nut" })
    end)
end)

S.test("install refuses package-owned cultivar links", function()
    fixture(function(f)
        local stage = f.root .. "/stage"
        file(stage .. "/payload/etc/profile.d/tamlinux.sh", "# profile\n")
        local digest = seal(stage, { version = "0.8.0" })
        for _, path in ipairs({ "usr/bin/tam", "usr/share/doc/tamlinux" }) do
            f.package("conflict-pkg", "1.0-1", { path })
            local r = f.install("install", "--stage", stage, "--digest", digest)
            T.eq(r.code, 1)
            T.contains(r.stderr, "source destination /" .. path .. " is owned by Arch package conflict-pkg")
            P.remove_tree(f.db .. "/conflict-pkg-1.0-1")
        end
    end)
end)

S.test("read-only preview validates retained rollback and Make installation", function()
    fixture(function(f)
        providers(f, nil, true)
        local operator, state = f.root .. "/operator", f.root .. "/var/lib/tamlinux"
        cmd({ "mkdir", "-p", operator .. "/grow" })
        cmd({ "cp", "Makefile", operator .. "/Makefile" })
        cmd({ "cp", "grow/main.lua", operator .. "/grow" })
        cmd({ "cp", "-R", "grow/lua", operator .. "/grow/lua" })
        cmd({ "mkdir", "-p", operator .. "/grow/lua/tam" })
        for _, name in ipairs({ "cli", "json", "posix", "proc", "sha256" }) do
            cmd({ "cp", "../libtam/lua/tam/" .. name .. ".lua", operator .. "/grow/lua/tam" })
        end
        local plan_file = operator .. "/plan.json"
        local function stage(version, text)
            local path = f.root .. "/stage-" .. version
            local relative = "/payload/etc/profile.d/tamlinux.sh"
            file(path .. relative, text)
            local digest = seal(path, { version = version, components = {} })
            local function preview() return f.install("preview", "--stage", path, "--digest", digest) end
            local function keep()
                local target = operator .. "/" .. digest
                assert(os.rename(path, target))
                path = target
                return path .. relative
            end
            return digest, preview, keep
        end
        local digest, preview, keep = stage("0.8.1", "one")
        local first = json.decode(good(preview()))
        T.eq(first.rollback, { kind = "clean" })
        T.eq(exists(state), false)
        local binary = keep()
        local host = cmd({ "uname", "-n" }):gsub("\n+$", "")
        local function plan(name, target)
            P.write(plan_file, json.encode({ host = name, target = target }))
        end
        local function install()
            return P.run({ "/usr/bin/make", "grow-install", "SOURCE_PLAN=" .. plan_file }, { cwd = operator })
        end
        plan("", first)
        T.contains(install().stderr, "host or root identity changed")
        plan(host, first)
        cmd({ "chmod", "755", binary })
        T.contains(install().stderr, "stage files differ")
        cmd({ "chmod", "644", binary })
        f.package("another-owner", "1-1", { "etc/profile.d/tamlinux.sh" })
        T.contains(install().stderr, "is owned by Arch package another-owner")
        local integration = f.root .. "/etc/profile.d/tamlinux.sh"
        T.eq(exists(integration), false)
        P.remove_tree(f.db .. "/another-owner-1-1")
        for _ = 1, 2 do good(install()) end
        local current = { kind = "source", manifest = digest }
        T.eq(json.decode(good(preview())).rollback, current)
        good(f.install("rollback"))
        T.eq(exists(integration), false)
        T.eq(json.decode(good(preview())).rollback, { kind = "clean" })
        good(install())
        T.eq(P.read(integration), "one")

        local _, preview_second, keep_second = stage("0.8.2", "two")
        local second = json.decode(good(preview_second()))
        T.eq(second.rollback, current)
        keep_second()
        plan(host, second)
        good(install())
        T.eq(P.read(integration), "two")
        good(f.install("rollback"))
        T.eq(P.read(integration), "one")
        local pending = state .. "/pending.json"
        P.write(pending, "{}")
        T.contains(preview().stderr, "pending installation")
        assert(os.remove(pending))
        cmd({ "chmod", "755", binary })
        T.contains(preview().stderr, "stage files differ")
        cmd({ "chmod", "644", binary })
        P.write(state .. "/integration/" .. digest .. "/etc/profile.d/tamlinux.sh", "changed")
        T.contains(preview().stderr, "retained integration file differs")
        T.eq(exists(pending), false)
    end)
end)

S.test("missing build tools list Arch packages", function()
    local problems = preflight.build_problems({ PATH = "/does-not-exist" })
    T.contains(problems, "cc (Arch package: gcc)")
    T.contains(problems, "pkg-config (Arch package: pkgconf)")
end)

S.test("package list covers build and native runtime providers", function()
    local declared = {}
    for _, spec in ipairs(preflight.declared_packages("grow/arch-packages")) do
        declared[package_name(spec)] = true
    end
    for _, entry in ipairs(preflight.build_commands) do
        T.ok(declared[package_name(entry[2])], "undeclared package " .. entry[2])
    end
    for _, entry in ipairs(preflight.build_headers) do
        T.ok(declared[package_name(entry[3])], "undeclared package " .. entry[3])
    end
    local has_chromium = false
    for _, entry in ipairs(preflight.runtime_commands) do
        T.ok(declared[package_name(entry[2])], "undeclared package " .. entry[2])
        if entry[1] == "chromium" then has_chromium = true end
    end
    for _, entry in ipairs(preflight.runtime_files) do
        T.ok(declared[package_name(entry[2])], "undeclared package " .. entry[2])
    end
    for _, name in ipairs({
        "hyprland", "hyprland-plugin-hyprbars", "hypridle", "quickshell",
        "python", "python-fonttools", "foot", "efl", "wl-clipboard", "ffmpeg",
        "xdg-terminal-exec", "gum", "ttf-jetbrains-mono-nerd",
    }) do
        T.eq(declared[name], nil)
    end
    for _, name in ipairs({ "adwaita-cursors", "chromium", "ttf-jetbrains-mono",
        "ttf-nerd-fonts-symbols-mono" }) do
        T.ok(declared[name], "missing declared package " .. name)
    end
    T.ok(has_chromium)
end)

S.test("version notes require the requested section and wrap at 72 columns", function()
    local ok, err = pcall(build.render_version_notes, "# Changelog\n\n## Unreleased\n\n- stale item\n", "0.6.32")
    T.eq(ok, false)
    T.contains(tostring(err), "no '## [0.6.32]' section")
    local notes = build.render_version_notes([[
# Changelog

## [0.6.37]

- real fix with a long bullet description that exceeds seventy-two columns so it wraps cleanly on normal monitors

## Unreleased

- stale
]], "0.6.37")
    T.match(notes, "^Tamlinux 0%.6%.37 version notes\n\n%- real fix")
    for line in notes:gmatch("[^\n]+") do T.ok(#line <= 72, line) end
end)

S.test("cultivar rootstocks.json and dependencies.json override fallback and validate rootstock", function()
    T.with_tempdir(function(tmp)
        local repo = tmp .. "/tamlinux"
        local function git(...)
            cmd({ "git", "-C", repo, ... })
        end
        cmd({ "git", "init", "-q", repo })
        git("config", "user.email", "test@example.com")
        git("config", "user.name", "Test")
        file(repo .. "/CULTIVAR", "Northern Torch\n")
        git("add", "CULTIVAR")
        git("commit", "-q", "-m", "old cultivar without json")

        -- Older cultivar commit without JSON falls back cleanly.
        T.eq(preflight.cultivar_dependencies(repo), nil)
        T.eq(preflight.cultivar_rootstock_problems(repo), {})
        T.eq(chop.cultivar_rootstock_seeds(repo), nil)

        -- Add rootstocks.json and dependencies.json and commit.
        file(repo .. "/rootstocks.json", [[
{
  "schema": 1,
  "rootstocks": {
    "arch-systemd": {
      "status": "supported",
      "core_seeds": { "base": ["base", "systemd"] }
    },
    "void-runit": {
      "status": "planned"
    }
  },
  "cultivars": {
    "Northern Torch": {
      "rootstocks": ["arch-systemd"]
    }
  }
}
]])
        file(repo .. "/dependencies.json", [[
{
  "schema": 1,
  "cultivars": {
    "Northern Torch": {
      "rootstocks": {
        "arch-systemd": {
          "groups": {
            "build_tools": ["gcc", "make"],
            "runtime": ["bash", "gcc"]
          }
        }
      }
    }
  }
}
]])
        git("add", "rootstocks.json", "dependencies.json")
        git("commit", "-q", "-m", "add rootstocks and dependencies json")

        local deps = preflight.cultivar_dependencies(repo)
        T.eq(deps, { "gcc", "make", "bash" })

        T.eq(preflight.cultivar_rootstock_problems(repo), {})

        local bad_rs = preflight.cultivar_rootstock_problems(repo, "HEAD", "void-runit")
        T.ok(#bad_rs >= 1)
        T.contains(bad_rs[1], "planned")

        local seeds = chop.cultivar_rootstock_seeds(repo, "HEAD", "arch-systemd")
        T.eq(seeds, { "base", "systemd" })
    end)
end)

S.test("hardware diagnostics detect MacBookPro11,3 dual-GPU, BCM4360, nouveau atomic, applesmc, and hid_apple", function()
    T.with_tempdir(function(tmp)
        local sys = tmp .. "/sysfs"
        file(sys .. "/sys/class/dmi/id/sys_vendor", "Apple Inc.\n")
        file(sys .. "/sys/class/dmi/id/product_name", "MacBookPro11,3\n")
        file(sys .. "/sys/block/sda/removable", "0\n")
        cmd({ "mkdir", "-p", sys .. "/sys/class/net/lo" })
        file(sys .. "/sys/class/drm/card0/driver", "nouveau\n")
        file(sys .. "/sys/class/drm/card0-eDP-1/status", "connected\n")
        file(sys .. "/sys/class/drm/card1/driver", "i915\n")
        file(sys .. "/sys/class/drm/card1-eDP-2/status", "disconnected\n")
        file(sys .. "/sys/module/nouveau/parameters/atomic", "0\n")
        file(sys .. "/sys/module/hid_apple/parameters/fnmode", "2\n")
        file(sys .. "/sys/class/hwmon/hwmon1/name", "applesmc\n")
        file(sys .. "/sys/bus/pci/devices/0000:03:00.0/vendor", "0x14e4\n")
        file(sys .. "/sys/bus/pci/devices/0000:03:00.0/device", "0x43a0\n")
        file(sys .. "/proc/meminfo", "MemTotal: 16384000 kB\nSwapTotal: 0 kB\n")

        local diag = preflight.hardware_diagnostics({ sysfs_root = sys })
        local text = preflight.format_hardware_diagnostics(diag)
        T.ok(diag.is_apple)
        T.eq(#diag.gpus, 2)
        T.contains(text, "broadcom-wl-dkms")
        T.contains(text, "Dual-GPU system detected")
        T.contains(text, "nouveau atomic modesetting is disabled")
        T.contains(text, "Apple SMC detected without mbpfan")
        T.contains(text, "hid_apple loaded (fnmode=2)")
    end)
end)

S.test("hardware diagnostics detect MacBook5,1 low memory, USB-only storage, forcedeth, BCM4322, and GeForce 9400M", function()
    T.with_tempdir(function(tmp)
        local sys = tmp .. "/sysfs"
        file(sys .. "/sys/class/dmi/id/product_name", "MacBook5,1\n")
        file(sys .. "/sys/block/sdb/removable", "1\n")
        file(sys .. "/sys/class/net/enp0s10/driver", "forcedeth\n")
        file(sys .. "/sys/bus/pci/devices/0000:02:00.0/vendor", "0x10de\n")
        file(sys .. "/sys/bus/pci/devices/0000:02:00.0/device", "0x0863\n")
        file(sys .. "/sys/bus/pci/devices/0000:03:00.0/vendor", "0x14e4\n")
        file(sys .. "/sys/bus/pci/devices/0000:03:00.0/device", "0x432b\n")
        file(sys .. "/proc/meminfo", "MemTotal: 2048000 kB\nSwapTotal: 0 kB\n")

        local diag = preflight.hardware_diagnostics({ sysfs_root = sys })
        local text = preflight.format_hardware_diagnostics(diag)
        T.contains(text, "Only removable storage detected")
        T.contains(text, "forcedeth.msi=0 forcedeth.msix=0")
        T.contains(text, "b43-fwcutter and b43-firmware")
        T.contains(text, "Low memory detected")
        T.contains(text, "GeForce 9400M")
    end)
end)

S.test("hardware diagnostics warn when nouveau atomic parameter is unreadable without root (B9)", function()
    T.with_tempdir(function(tmp)
        local sys = tmp .. "/sysfs"
        file(sys .. "/sys/class/drm/card0/driver", "nouveau\n")
        local atomic_path = sys .. "/sys/module/nouveau/parameters/atomic"
        file(atomic_path, "0\n")
        cmd({ "chmod", "000", atomic_path })

        local ok_run, err = pcall(function()
            local fh = io.open(atomic_path, "r")
            if fh then
                fh:close()
                -- Running as root bypasses chmod 000; remove file so fallback still runs.
                os.remove(atomic_path)
            end

            -- 1. Unreadable with no cmdline or modprobe.d
            local diag1 = preflight.hardware_diagnostics({ sysfs_root = sys })
            local text1 = preflight.format_hardware_diagnostics(diag1)
            T.ok(diag1.has_nouveau)
            T.eq(diag1.nouveau_atomic, nil)
            T.eq(diag1.nouveau_atomic_requested, nil)
            T.contains(text1, "[warn] nouveau_atomic:")
            T.contains(text1, "could not be read without root")

            -- 2. Unreadable with /usr/lib/modprobe.d requesting atomic=1
            file(sys .. "/usr/lib/modprobe.d/50-tamlinux-nouveau.conf", "options nouveau atomic=1\n")
            local diag2 = preflight.hardware_diagnostics({ sysfs_root = sys })
            local text2 = preflight.format_hardware_diagnostics(diag2)
            T.eq(diag2.nouveau_atomic_requested, 1)
            T.eq(diag2.nouveau_atomic_source, "modprobe.d")
            T.contains(text2, "[warn] nouveau_atomic:")
            T.contains(text2, "modprobe.d requests atomic=1")
            T.contains(text2, "initramfs")

            -- 3. /etc/modprobe.d overrides same basename to atomic=0
            file(sys .. "/etc/modprobe.d/50-tamlinux-nouveau.conf", "options nouveau atomic=0\n")
            local diag3 = preflight.hardware_diagnostics({ sysfs_root = sys })
            local text3 = preflight.format_hardware_diagnostics(diag3)
            T.eq(diag3.nouveau_atomic_requested, 0)
            T.eq(diag3.nouveau_atomic_source, "modprobe.d")
            T.contains(text3, "[warn] nouveau_atomic:")
            T.contains(text3, "requested off")

            -- 4. /proc/cmdline nouveau.atomic=1 overrides modprobe.d
            file(sys .. "/proc/cmdline", "root=/dev/sda2 nouveau.atomic=1 quiet\n")
            local diag4 = preflight.hardware_diagnostics({ sysfs_root = sys })
            local text4 = preflight.format_hardware_diagnostics(diag4)
            T.eq(diag4.nouveau_atomic_requested, 1)
            T.eq(diag4.nouveau_atomic_source, "cmdline")
            T.contains(text4, "[info] nouveau_atomic:")
            T.contains(text4, "/proc/cmdline")
        end)

        if exists(atomic_path) then
            cmd({ "chmod", "600", atomic_path })
        end
        if not ok_run then error(err) end
    end)
end)

local function make_gentoo_root(root, os_release, packages)
    file(root .. "/usr/lib/os-release", os_release or "NAME='Gentoo'\nID='gentoo'\nPRETTY_NAME='Gentoo Linux'\n")
    file(root .. "/usr/lib/python-exec/python-exec2", "#!/bin/sh\n", "755")
    cmd({ "mkdir", "-p", root .. "/usr/bin" })
    cmd({ "ln", "-s", "../lib/python-exec/python-exec2", root .. "/usr/bin/emerge" })
    for _, path in ipairs({
        "usr/bin/openrc", "usr/bin/rc-service", "usr/bin/rc-update",
        "etc/init.d/dbus", "etc/init.d/elogind",
        "usr/bin/dbus-run-session", "usr/bin/loginctl", "usr/bin/lua5.5",
        "usr/libexec/xdg-desktop-portal",
    }) do
        file(root .. "/" .. path, "#!/bin/sh\n", "755")
    end
    file(root .. "/usr/share/icons/Adwaita/cursors/left_ptr", "cursor\n", "644")
    file(root .. "/usr/share/fonts/symbols-nerd-font/SymbolsNerdFontMono-Regular.ttf", "font\n", "644")
    cmd({ "mkdir", "-p", root .. "/var/db/pkg" })
    for atom_pf, contents in pairs(packages or {}) do
        local pkg_dir = root .. "/var/db/pkg/" .. atom_pf
        cmd({ "mkdir", "-p", pkg_dir })
        if contents ~= false then
            file(pkg_dir .. "/CONTENTS", contents, "644")
        end
    end
end

S.test("Gentoo detects single/double/unquoted os-release and keeps unsupported actions blocked", function()
    local cases = {
        "ID='gentoo'\n",
        'ID="gentoo"\n',
        "ID=gentoo\r\n",
    }
    for _, text in ipairs(cases) do
        T.with_tempdir(function(root)
            file(root .. "/usr/lib/os-release", text)
            T.eq(preflight.detect_rootstock(root), "gentoo-openrc")
            T.eq(preflight.lua_command(root), "/usr/bin/lua5.5")
        end)
    end
    T.with_tempdir(function(tmp)
        local root = tmp .. "/root"
        local empty_repos = tmp .. "/repos"
        local empty_work = tmp .. "/work"
        cmd({ "mkdir", "-p", empty_repos, empty_work })
        make_gentoo_root(root, nil, {
            ["sys-apps/openrc-0.64.4"] = "obj /usr/bin/openrc " .. ("a"):rep(32) .. " 1700000000\n",
        })
        for _, action in ipairs({ "chop", "pack-media", "serve" }) do
            local r = P.run({ (arg and arg[-1]) or "lua5.5", "-E", "grow/main.lua", action, "--root", root })
            T.eq(r.code, 1, action .. ": " .. r.stdout .. r.stderr)
            T.contains(r.stderr, preflight.gentoo_pending)
            T.not_contains(r.stdout .. r.stderr, "pacman")
            T.not_contains(r.stdout .. r.stderr, "apk add")
            T.not_contains(r.stdout .. r.stderr, "xbps-install")
        end
        for _, action in ipairs({
            "grow", "guide", "build", "install", "deps", "verify",
            "rollback", "resume", "uninstall", "fetch", "check-sources", "delivery",
        }) do
            -- An empty medium keeps the source actions off the network.
            local r = P.run({
                (arg and arg[-1]) or "lua5.5", "-E", "grow/main.lua", action,
                "--root", root, "--repos", empty_repos, "--work", empty_work,
                "--source", "media", "--media", empty_repos, action == "guide" and "--dry-run" or nil,
            })
            T.not_contains(r.stderr, preflight.gentoo_runtime_problem)
        end
    end)
end)

-- On 2026-12-25 "uninstall --dry-run" removed a live installation.
S.test("--dry-run stops every action but guide before it does anything", function()
    T.with_tempdir(function(root)
        file(root .. "/usr/lib/os-release", "ID=arch\n")
        file(root .. "/usr/lib/tamlinux/versions/keep", "kept\n")
        local function tree() return P.run({ "find", root, "-printf", "%p %T@ %s\n" }).stdout end
        local before = tree()
        for _, action in ipairs({
            "grow", "build", "install", "apply", "deps", "preflight", "status", "verify", "rollback",
            "resume", "uninstall", "chop", "fetch", "check-sources", "delivery", "pack-media",
        }) do
            local r = P.run({
                (arg and arg[-1]) or "lua5.5", "-E", "grow/main.lua", action, "--root", root,
                "--repos", root .. "/repos", "--work", root .. "/work", "--dry-run",
            })
            T.eq(r.code, 1, action)
            T.contains(r.stderr, "--dry-run works only with guide", action)
        end
        T.eq(tree(), before)
    end)
end)

S.test("Gentoo NetworkManager handover restores exact runlevels and refuses non-symlink entries", function()
    -- Already enabled: no commands, no revert.
    T.with_tempdir(function(root)
        cmd({ "mkdir", "-p", root .. "/etc/runlevels/default" })
        cmd({ "ln", "-s", "/etc/init.d/NetworkManager", root .. "/etc/runlevels/default/NetworkManager" })
        local cmds, revert = preflight.gentoo_network_commands(root)
        T.eq(cmds, {})
        T.eq(revert, {})
    end)

    -- Neither conflict present: enable NetworkManager only.
    T.with_tempdir(function(root)
        cmd({ "mkdir", "-p", root .. "/etc/runlevels/default" })
        cmd({ "ln", "-s", "/etc/init.d/net.lo", root .. "/etc/runlevels/default/net.lo" })
        local cmds, revert = preflight.gentoo_network_commands(root)
        T.eq(cmds, { "rc-update add NetworkManager default && rc-service NetworkManager start" })
        T.eq(revert, { "rc-service NetworkManager stop && rc-update del NetworkManager default" })
    end)

    -- dhcpcd (default), wpa_supplicant (default), net.eth0 (boot), while preserving net.lo.
    T.with_tempdir(function(root)
        cmd({ "mkdir", "-p", root .. "/etc/runlevels/boot", root .. "/etc/runlevels/default" })
        cmd({ "ln", "-s", "/etc/init.d/net.lo", root .. "/etc/runlevels/boot/net.lo" })
        cmd({ "ln", "-s", "/etc/init.d/net.eth0", root .. "/etc/runlevels/boot/net.eth0" })
        cmd({ "ln", "-s", "/etc/init.d/dhcpcd", root .. "/etc/runlevels/default/dhcpcd" })
        cmd({ "ln", "-s", "/etc/init.d/wpa_supplicant", root .. "/etc/runlevels/default/wpa_supplicant" })
        local cmds, revert = preflight.gentoo_network_commands(root)
        T.eq(cmds, {
            "rc-update del net.eth0 boot && rc-service net.eth0 stop",
            "rc-update del dhcpcd default && rc-service dhcpcd stop",
            "rc-update del wpa_supplicant default && rc-service wpa_supplicant stop",
            "rc-update add NetworkManager default && rc-service NetworkManager start",
        })
        T.eq(revert, {
            "rc-service NetworkManager stop && rc-update del NetworkManager default",
            "rc-update add net.eth0 boot && rc-service net.eth0 start",
            "rc-update add dhcpcd default && rc-service dhcpcd start",
            "rc-update add wpa_supplicant default && rc-service wpa_supplicant start",
        })
    end)

    -- Non-symlink conflict entry stops safely.
    T.with_tempdir(function(root)
        file(root .. "/etc/runlevels/default/dhcpcd", "custom\n", "755")
        local cmds, reason = preflight.gentoo_network_commands(root)
        T.eq(cmds, nil)
        T.contains(reason, "/etc/runlevels/default/dhcpcd is not a plain service link")
    end)
end)

S.test("Gentoo rejects wrong init while accepting sys-apps/systemd-utils", function()
    -- Real OpenRC desktop stage3 ships sys-apps/systemd-utils.
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, {
            ["sys-apps/openrc-0.64.4"] = "obj /usr/bin/openrc " .. ("a"):rep(32) .. " 1700000000\n",
            ["sys-apps/systemd-utils-260.1-r1"] = "obj /usr/bin/udevadm " .. ("b"):rep(32) .. " 1700000000\n",
        })
        T.eq(preflight.gentoo_openrc_problems(root), {})
    end)

    -- Active /run/systemd/system must fail on both Alpine and Gentoo OpenRC.
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, {
            ["sys-apps/openrc-0.64.4"] = "",
        })
        cmd({ "mkdir", "-p", root .. "/run/systemd/system" })
        local probs = table.concat(preflight.gentoo_openrc_problems(root), "\n")
        T.contains(probs, "wrong init: systemd is active")
        local alpine_probs = table.concat(preflight.openrc_problems(root), "\n")
        T.contains(alpine_probs, "wrong init: systemd is active (/run/systemd/system); Alpine OpenRC required")
    end)

    -- Shared OpenRC init checks catch missing binaries on Gentoo without asking for apk or util-linux-login.
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, { ["sys-apps/openrc-0.64.4"] = "" })
        cmd({ "rm", "-f", root .. "/usr/bin/openrc", root .. "/etc/init.d/dbus", root .. "/etc/init.d/elogind" })
        local probs = table.concat(preflight.gentoo_openrc_problems(root), "\n")
        T.contains(probs, "missing Gentoo executable /usr/bin/openrc")
        T.contains(probs, "missing Gentoo executable /etc/init.d/dbus")
        T.contains(probs, "missing Gentoo executable /etc/init.d/elogind")
        T.not_contains(probs, "sbin/apk")
        T.not_contains(probs, "util-linux-login")
        T.not_contains(probs, "apk database")
    end)

    -- Gentoo OpenRC service commands enable only dbus and elogind (no setup-devd, no polkit init script).
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, { ["sys-apps/openrc-0.64.4"] = "" })
        T.eq(preflight.gentoo_openrc_service_commands(root), {
            "rc-update add dbus default && rc-service dbus start",
            "rc-update add elogind default && rc-service elogind start",
            "rc-update add chronyd default && rc-service chronyd start",
        })
        file(root .. "/etc/runlevels/default/dbus", "")
        T.eq(preflight.gentoo_openrc_service_commands(root), {
            "rc-update add elogind default && rc-service elogind start",
            "rc-update add chronyd default && rc-service chronyd start",
        })
        file(root .. "/etc/runlevels/default/ntpd", "")
        file(root .. "/etc/runlevels/default/elogind", "")
        T.eq(preflight.gentoo_openrc_service_commands(root), {})
    end)

    -- Installed sys-apps/systemd must fail.
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, {
            ["sys-apps/systemd-257-r1"] = "obj /usr/bin/systemctl " .. ("c"):rep(32) .. " 1700000000\n",
        })
        local probs = table.concat(preflight.gentoo_openrc_problems(root), "\n")
        T.contains(probs, "wrong init: sys-apps/systemd is installed")
    end)

    -- Without the icon font the bar shows empty boxes.
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, { ["sys-apps/openrc-0.64.4"] = "" })
        local font = "/usr/share/fonts/symbols-nerd-font/SymbolsNerdFontMono-Regular.ttf"
        assert(os.remove(root .. font))
        T.eq(preflight.gentoo_openrc_problems(root), {
            "missing Gentoo file " .. font .. " (Portage package: media-fonts/symbols-nerd-font)",
        })
    end)

    -- Escaping symlink for /usr/bin/emerge must fail.
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, { ["sys-apps/openrc-0.64.4"] = "" })
        cmd({ "rm", "-f", root .. "/usr/bin/emerge" })
        cmd({ "ln", "-s", "/bin/sh", root .. "/usr/bin/emerge" })
        local probs = table.concat(preflight.gentoo_openrc_problems(root), "\n")
        T.contains(probs, "missing Gentoo executable /usr/bin/emerge")
    end)
end)

S.test("Gentoo Portage ownership detects collisions, virtuals, spaces, symlinks, and merged-usr aliases", function()
    T.with_tempdir(function(root)
        local md5 = ("0123456789abcdef"):rep(2)
        make_gentoo_root(root, nil, {
            ["virtual/udev-217-r7"] = "",
            ["app-misc/demo-1.2.3_p4-r1"] = table.concat({
                "dir /etc",
                "dir /etc/profile.d",
                "obj /etc/profile.d/tamlinux.sh " .. md5 .. " 1700000000",
                "obj /usr/share/doc/my file.txt " .. md5 .. " 1700000001",
                "sym /usr/bin/tam -> ../lib/tamlinux/current/bin/tam 1700000002",
                "obj /bin/alias-cmd " .. md5 .. " 1700000003",
                "obj /sbin/sbin-cmd " .. md5 .. " 1700000006",
                "fif /run/demo.fifo 1700000004",
                "dev /dev/demo 1700000005",
            }, "\n") .. "\n",
            ["dev-lang/tamlinux-lua-5.5.1"] = "obj /usr/bin/lua5.5 " .. md5 .. " 1700000000\n",
        })
        cmd({ "ln", "-s", "usr/bin", root .. "/bin" })
        cmd({ "ln", "-s", "/usr/bin", root .. "/sbin" })

        local probs = preflight.ownership_problems(root, {
            "etc/profile.d",
            "etc/profile.d/tamlinux.sh",
            "usr/share/doc/my file.txt",
            "usr/bin/tam",
            "usr/bin/alias-cmd",
            "usr/bin/sbin-cmd",
            "usr/bin/tam-new",
        })
        T.eq(probs, {
            "source destination /etc/profile.d/tamlinux.sh is owned by Portage package app-misc/demo",
            "source destination /usr/bin/alias-cmd is owned by Portage package app-misc/demo",
            "source destination /usr/bin/sbin-cmd is owned by Portage package app-misc/demo",
            "source destination /usr/bin/tam is owned by Portage package app-misc/demo",
            "source destination /usr/share/doc/my file.txt is owned by Portage package app-misc/demo",
        })

        -- Transaction check_ownership enforces Portage ownership during stage preflight.
        local tx = require("tam_grow.transaction").new(root)
        local ok_own, err_own = pcall(tx.check_ownership, tx, { ["etc/profile.d/tamlinux.sh"] = { 420, ("a"):rep(64) } })
        T.eq(ok_own, false)
        T.contains(tostring(err_own), "owned by Portage package app-misc/demo")

        -- missing_portage_packages checks exact category/PN atoms and validates syntax.
        T.eq(preflight.missing_portage_packages(root, { "virtual/udev", "app-misc/demo", "dev-lang/tamlinux-lua", "sys-apps/openrc" }),
            { "sys-apps/openrc" })
        local ok_bad, err_bad = pcall(preflight.missing_portage_packages, root, { "../evil/pkg" })
        T.eq(ok_bad, false)
        T.contains(tostring(err_bad), "invalid Portage package atom")
    end)
end)

S.test("Gentoo Portage VDB fails closed on missing, escaping, malformed, and mid-merge metadata", function()
    local md5 = ("a"):rep(32)
    -- Missing CONTENTS file.
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, { ["app-misc/no-contents-1.0"] = false })
        local ok, err = pcall(preflight.ownership_problems, root, { "usr/bin/x" })
        T.eq(ok, false)
        T.contains(tostring(err), "missing required Portage CONTENTS")
    end)

    -- In-progress -MERGING- directory.
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, { ["app-misc/-MERGING-demo-1.0"] = "" })
        local ok, err = pcall(preflight.ownership_problems, root, { "usr/bin/x" })
        T.eq(ok, false)
        T.contains(tostring(err), "incomplete Portage transaction")
    end)

    -- Escaping CONTENTS symlink.
    T.with_tempdir(function(dir)
        local root, outside = dir .. "/root", dir .. "/outside"
        file(outside, "obj /usr/bin/x " .. md5 .. " 1700000000\n", "644")
        make_gentoo_root(root, nil, { ["app-misc/demo-1.0"] = false })
        cmd({ "ln", "-s", outside, root .. "/var/db/pkg/app-misc/demo-1.0/CONTENTS" })
        local ok, err = pcall(preflight.ownership_problems, root, { "usr/bin/x" })
        T.eq(ok, false)
        T.contains(tostring(err), "unsafe symlink")
    end)

    -- Escaping var/db/pkg symlink.
    T.with_tempdir(function(dir)
        local root, outside = dir .. "/root", dir .. "/outside-pkg"
        cmd({ "mkdir", "-p", outside })
        make_gentoo_root(root, nil, {})
        cmd({ "rmdir", root .. "/var/db/pkg" })
        cmd({ "ln", "-s", outside, root .. "/var/db/pkg" })
        local ok, err = pcall(preflight.ownership_problems, root, { "usr/bin/x" })
        T.eq(ok, false)
        T.contains(tostring(err), "unsafe symlink")
    end)

    -- Escaping category symlink and package dir symlink.
    T.with_tempdir(function(dir)
        local root, outside = dir .. "/root", dir .. "/outside-cat"
        cmd({ "mkdir", "-p", outside })
        make_gentoo_root(root, nil, {})
        cmd({ "ln", "-s", outside, root .. "/var/db/pkg/app-misc" })
        local ok, err = pcall(preflight.ownership_problems, root, { "usr/bin/x" })
        T.eq(ok, false)
        T.contains(tostring(err), "unsafe symlink")
    end)

    -- Escaping path (..) inside CONTENTS.
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, {
            ["app-misc/demo-1.0"] = "obj /usr/../etc/shadow " .. md5 .. " 1700000000\n",
        })
        local ok, err = pcall(preflight.ownership_problems, root, { "etc/shadow" })
        T.eq(ok, false)
        T.contains(tostring(err), "escaping Portage path")
    end)

    -- Malformed CONTENTS line and malformed PF name.
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, {
            ["app-misc/demo-1.0"] = "bogus /usr/bin/x\n",
        })
        local ok, err = pcall(preflight.ownership_problems, root, { "usr/bin/x" })
        T.eq(ok, false)
        T.contains(tostring(err), "malformed Portage CONTENTS")
    end)
    T.with_tempdir(function(root)
        make_gentoo_root(root, nil, {
            ["app-misc/unversioned"] = "",
        })
        local ok, err = pcall(preflight.ownership_problems, root, { "usr/bin/x" })
        T.eq(ok, false)
        T.contains(tostring(err), "malformed Portage package name")
    end)
end)

S.test("Gentoo build_problems checks lua5.5, cmp, Portage hints, and libelogind fallback", function()
    T.with_tempdir(function(bin)
        local log = bin .. "/calls"
        for _, name in ipairs({ "ar", "file", "git", "make", "tic", "wayland-scanner" }) do
            file(bin .. "/" .. name, "#!/bin/sh\nexit 0\n", "755")
        end
        file(bin .. "/cc", "#!/bin/sh\nexit 0\n", "755")
        file(bin .. "/pkg-config", [[#!/bin/sh
echo "$*" >> "]] .. log .. [["
for a in "$@"; do
  case "$a" in
    libsystemd) exit 1 ;;
    libelogind) echo "-I/usr/include/elogind"; exit 0 ;;
  esac
done
exit 0
]], "755")
        local problems = preflight.build_problems({ PATH = bin }, "gentoo-openrc")
        local joined = table.concat(problems, "\n")
        T.contains(joined, "lua5.5 (Portage package: dev-lang/tamlinux-lua)")
        T.contains(joined, "cmp (Portage package: sys-apps/diffutils)")
        T.not_contains(joined, "pkg-config:libsystemd")
        T.not_contains(joined, "cannot link sd-bus")
        T.not_contains(joined, "Arch package:")
        local calls = P.read(log)
        T.contains(calls, "--cflags libsystemd")
        T.contains(calls, "--cflags libelogind")
        T.contains(calls, "--cflags --libs libelogind")
    end)
end)

S.test("Gentoo transaction install enforces rootstock, runtime, and Portage ownership checks via --plan and --root", function()
    T.with_tempdir(function(tmp)
        local fs = require("tam.posix")
        local md5 = ("a"):rep(32)
        local root = tmp .. "/gentoo-root"
        local operator = tmp .. "/operator"
        local stock_issue = "\nThis is \\n (\\s \\m \\r) \\t\n\n"
        make_gentoo_root(root, "NAME='Gentoo'\nID='gentoo'\nPRETTY_NAME='Gentoo Linux'\nVERSION_ID='2.18'\n", {
            ["sys-apps/openrc-0.64.4"] = "obj /usr/bin/openrc " .. md5 .. " 1700000000\n",
            ["sys-apps/systemd-utils-260.1-r1"] = "obj /usr/bin/udevadm " .. md5 .. " 1700000000\n",
        })
        file(root .. "/etc/issue", stock_issue, "644")
        local canonical_root = assert(fs.realpath(root))
        local stat = assert(fs.stat(canonical_root))
        local host = cmd({ "uname", "-n" }):gsub("\n+$", "")

        local function make_plan(version, rootstock, files_map)
            local stage = tmp .. "/stage-" .. version .. "-" .. (rootstock or "arch")
            for rel, body in pairs(files_map) do file(stage .. "/payload/" .. rel, body, "644") end
            local digest = seal(stage, { version = version, rootstock = rootstock, components = {} })
            cmd({ "mkdir", "-p", operator })
            cmd({ "chmod", "755", operator })
            local plan_stage = operator .. "/" .. digest
            if not exists(plan_stage) then assert(os.rename(stage, plan_stage)) end
            local plan_file = operator .. "/plan-" .. digest:sub(1, 8) .. ".json"
            file(plan_file, json.encode({
                host = host,
                target = {
                    version = version,
                    components = {},
                    manifest = digest,
                    root = canonical_root,
                    rootIdentity = { stat.dev, stat.ino },
                    rollback = { kind = "clean" },
                },
            }), "644")
            return digest, plan_stage, plan_file
        end

        local lua_bin = (arg and arg[-1]) or "lua5.5"

        -- 1. Foreign rootstocks refused via both --plan and --root without modifying target.
        for _, foreign in ipairs({ "arch-systemd", "alpine-openrc", "void-runit" }) do
            local digest, stage, plan = make_plan("0.8.10", foreign, { ["etc/profile.d/tamlinux.sh"] = "# " .. foreign .. "\n" })
            local r_plan = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", plan })
            T.eq(r_plan.code, 1)
            T.contains(r_plan.stderr, "built for " .. foreign .. ", but the target is gentoo-openrc")
            T.eq(exists(canonical_root .. "/var/lib/tamlinux"), false)
            local r_root = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install",
                "--root", canonical_root, "--stage", stage, "--digest", digest })
            T.eq(r_root.code, 1)
            T.contains(r_root.stderr, "built for " .. foreign .. ", but the target is gentoo-openrc")
            T.eq(exists(canonical_root .. "/var/lib/tamlinux/active.json"), false)
            T.eq(exists(canonical_root .. "/etc/profile.d/tamlinux.sh"), false)
            P.remove_tree(canonical_root .. "/var/lib/tamlinux")
        end

        -- 2. Missing CONTENTS, mid-merge, sys-apps/systemd, and /run/systemd/system fail closed via --plan.
        local welcome = "\nWelcome to Tamlinux 0.8.10!\nRootstock: \\S{PRETTY_NAME}\nBuild: \\S{BUILD_ID}\nKernel: \\r\n"
        local gentoo_digest, gentoo_stage, gentoo_plan = make_plan("0.8.10", "gentoo-openrc", {
            ["etc/profile.d/tamlinux.sh"] = "# gentoo\n",
            ["usr/lib/issue.d/70-tamlinux.issue"] = welcome,
        })
        P.remove_tree(canonical_root .. "/var/lib/tamlinux")

        local broken_pkg = canonical_root .. "/var/db/pkg/app-misc/no-contents-1.0"
        cmd({ "mkdir", "-p", broken_pkg })
        local r_no_contents = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", gentoo_plan })
        T.eq(r_no_contents.code, 1)
        T.contains(r_no_contents.stderr, "missing required Portage CONTENTS")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux"), false)
        P.remove_tree(broken_pkg)

        local merging = canonical_root .. "/var/db/pkg/app-misc/-MERGING-demo-1.0"
        file(merging .. "/CONTENTS", "", "644")
        local r_merging = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", gentoo_plan })
        T.eq(r_merging.code, 1)
        T.contains(r_merging.stderr, "incomplete Portage transaction")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux"), false)
        P.remove_tree(merging)

        local systemd_pkg = canonical_root .. "/var/db/pkg/sys-apps/systemd-257-r1"
        file(systemd_pkg .. "/CONTENTS", "obj /usr/bin/systemctl " .. md5 .. " 1700000000\n", "644")
        local r_systemd = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", gentoo_plan })
        T.eq(r_systemd.code, 1)
        T.contains(r_systemd.stderr, "wrong init: sys-apps/systemd is installed")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux"), false)
        P.remove_tree(systemd_pkg)

        cmd({ "mkdir", "-p", canonical_root .. "/run/systemd/system" })
        local r_run_systemd = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", gentoo_plan })
        T.eq(r_run_systemd.code, 1)
        T.contains(r_run_systemd.stderr, "wrong init: systemd is active")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux"), false)
        P.remove_tree(canonical_root .. "/run")

        -- 3. Colliding Portage file refused via both --plan and --root with zero target mutation.
        local ext_pkg = canonical_root .. "/var/db/pkg/app-misc/demo-1.0"
        file(ext_pkg .. "/CONTENTS", "obj /etc/profile.d/tamlinux.sh " .. md5 .. " 1700000000\n", "644")
        local r_col_plan = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", gentoo_plan })
        T.eq(r_col_plan.code, 1)
        T.contains(r_col_plan.stderr, "owned by Portage package app-misc/demo")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux/active.json"), false)
        T.eq(exists(canonical_root .. "/etc/profile.d/tamlinux.sh"), false)
        local r_col_root = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install",
            "--root", canonical_root, "--stage", gentoo_stage, "--digest", gentoo_digest })
        T.eq(r_col_root.code, 1)
        T.contains(r_col_root.stderr, "owned by Portage package app-misc/demo")
        T.eq(exists(canonical_root .. "/var/lib/tamlinux/active.json"), false)
        T.eq(exists(canonical_root .. "/etc/profile.d/tamlinux.sh"), false)
        P.remove_tree(ext_pkg)

        -- 4. Clean valid gentoo-openrc target installs cleanly via --plan and omits missing BUILD_ID.
        local r_ok = P.run({ lua_bin, "-E", "grow/main.lua", "transaction", "install", "--plan", gentoo_plan })
        T.eq(r_ok.code, 0, r_ok.stdout .. r_ok.stderr)
        T.eq(P.read(canonical_root .. "/etc/profile.d/tamlinux.sh"), "# gentoo\n")
        T.eq(P.read(canonical_root .. "/etc/issue"),
            "\nWelcome to Tamlinux 0.8.10!\nRootstock: \\S{PRETTY_NAME}\nKernel: \\r\n")
        T.eq(P.read(canonical_root .. "/etc/issue"):find("Build:", 1, true), nil)
        -- agetty would print the welcome a second time from /usr/lib/issue.d.
        T.eq(P.read(canonical_root .. "/etc/issue.d/70-tamlinux.issue"), "")
    end)
end)

return S
