-- End-to-end bare-rootstock lifecycle test for non-pacman tam-bud.
local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/../tools/lib/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local proc = require("tam.proc")
local json = require("tam.json")
local sha256 = require("tam.sha256")
local T = require("test")

local BUD_ROOT = assert(posix.realpath(script_dir .. "/.."))
local REPOS = posix.dirname(BUD_ROOT)
local PAYLOAD_CURRENT = "usr/lib/tamlinux/current"
local GROW_ENTRY = BUD_ROOT .. "/grow/main.lua"

local S = T.suite("test_bud_lifecycle")

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function make_inventory(payload_dir)
    local entries = {}
    local files = posix.walk_files(payload_dir)
    for i = 1, #files do
        local f = files[i]
        entries[f.rel] = { f.stat.perm, assert(sha256.file(f.path)) }
    end
    return entries
end

S.test("test_bare_rootstock_bud_grow_upgrade_rollback_uninstall", function()
    local old_umask = posix.C.umask(tonumber("022", 8))
    local ok, err = pcall(function()
        T.with_tempdir(function(scratch)
            local root = scratch .. "/root"
            assert(posix.makedirs(root, tonumber("755", 8)))

            -- 1. Install tam-bud into a bare rootstock (no pacman!).
            proc.run({
                "/usr/bin/make", "-C", BUD_ROOT, "install-bud",
                "REPOS=" .. REPOS, "DESTDIR=" .. root,
            }, { capture = true, check = true })

            -- Verify ONLY /usr/bin/{tam,tam-go,tam-grow,tam-wipe} + /usr/share/doc/tamlinux/ exist, and zero /usr/lib/libtam*.
            local walked = posix.walk_files(root)
            local installed_top = {}
            for i = 1, #walked do
                installed_top[i] = walked[i].rel
            end
            table.sort(installed_top)
            T.contains(installed_top, "usr/bin/tam")
            T.contains(installed_top, "usr/bin/tam-go")
            T.contains(installed_top, "usr/bin/tam-grow")
            T.contains(installed_top, "usr/bin/tam-wipe")
            local has_doc = false
            local has_libtam = false
            for i = 1, #installed_top do
                local p = installed_top[i]
                if p:sub(1, #"usr/share/doc/tamlinux/") == "usr/share/doc/tamlinux/" then
                    has_doc = true
                end
                if p:find("libtam", 1, true) then
                    has_libtam = true
                end
                T.ok(
                    p == "usr/bin/tam" or p == "usr/bin/tam-go" or p == "usr/bin/tam-grow"
                        or p == "usr/bin/tam-wipe"
                        or p:sub(1, #"usr/share/doc/tamlinux/") == "usr/share/doc/tamlinux/",
                    "unexpected bud file: " .. p
                )
            end
            T.ok(has_doc, "expected files under usr/share/doc/tamlinux/")
            T.is_false(has_libtam, "unexpected libtam file in bud install")

            -- 2. Read bud docs immediately from /usr/share/doc/tamlinux/ using the bud binary,
            -- and check standalone tam-go / tam-grow / tam-wipe entry points.
            local tam_bin = root .. "/usr/bin/tam"
            local go_bin = root .. "/usr/bin/tam-go"
            local grow_bin = root .. "/usr/bin/tam-grow"
            local wipe_bin = root .. "/usr/bin/tam-wipe"
            local bud_docs = root .. "/usr/share/doc/tamlinux"
            local home = scratch .. "/home"
            assert(posix.makedirs(home))
            local env = {
                PATH = "/usr/bin:/bin",
                HOME = home,
                TAM_KNOWLEDGE_DIR = bud_docs,
            }
            local hi_out = proc.run({ tam_bin, "hi", "--pipe" }, {
                env = env, capture = true, check = true,
            }).stdout
            T.ok(#trim(hi_out) > 20, hi_out)
            local show_out = proc.run({ tam_bin, "show", "--pipe" }, {
                env = env, capture = true, check = true,
            }).stdout
            T.ok(#trim(show_out) > 20, show_out)
            local go_help = proc.run({ go_bin, "--help" }, {
                env = env, capture = true, check = true,
            }).stdout
            T.contains(go_help, "tam-go")
            local go_list = proc.run({ go_bin, "--list" }, {
                env = env, capture = true, check = true,
            }).stdout
            T.contains(go_list, "tam-guide")
            local go_check = proc.run({ go_bin, "--check" }, {
                env = env, capture = true, check = true,
            }).stdout
            T.contains(go_check, "activities installed")
            local grow_help = proc.run({ grow_bin, "--help" }, {
                env = env, capture = true, check = true,
            }).stdout
            T.contains(grow_help, "tam-grow")
            local wipe_help = proc.run({ wipe_bin, "--help" }, {
                env = env, capture = true, check = true,
            }).stdout
            T.contains(wipe_help, "wipe")

            -- 3. Grow a Tamlinux scion (v1) over tam-bud into /usr/lib/tamlinux/.
            local tam_bytes = assert(posix.read_file(tam_bin))
            local go_bytes = assert(posix.read_file(go_bin))
            local grow_bytes = assert(posix.read_file(grow_bin))
            local wipe_bytes = assert(posix.read_file(wipe_bin))

            local function make_stage(version, hello_text)
                local stage = scratch .. "/stage-" .. version
                local payload = stage .. "/payload"
                local cdir = payload .. "/" .. PAYLOAD_CURRENT
                assert(posix.makedirs(cdir .. "/bin"))
                assert(posix.write_file(cdir .. "/bin/tam", tam_bytes))
                assert(posix.chmod(cdir .. "/bin/tam", tonumber("755", 8)))
                assert(posix.write_file(cdir .. "/bin/tam-go", go_bytes))
                assert(posix.chmod(cdir .. "/bin/tam-go", tonumber("755", 8)))
                assert(posix.write_file(cdir .. "/bin/tam-grow", grow_bytes))
                assert(posix.chmod(cdir .. "/bin/tam-grow", tonumber("755", 8)))
                assert(posix.write_file(cdir .. "/bin/tam-wipe", wipe_bytes))
                assert(posix.chmod(cdir .. "/bin/tam-wipe", tonumber("755", 8)))
                assert(posix.write_file(cdir .. "/bin/tam-hello", "#!/bin/sh\necho " .. hello_text .. "\n"))
                assert(posix.chmod(cdir .. "/bin/tam-hello", tonumber("755", 8)))
                assert(posix.write_file(cdir .. "/VERSION", version .. "\n"))
                assert(posix.makedirs(cdir .. "/share/doc"))
                assert(posix.write_file(cdir .. "/share/doc/index.html", "<h1>Scion " .. version .. "</h1>\n"))
                assert(posix.makedirs(payload .. "/etc/profile.d"))
                assert(posix.write_file(payload .. "/etc/profile.d/tamlinux.sh", "# profile\n"))

                local manifest_path = stage .. "/manifest.json"
                local manifest_data = json.encode({
                    version = version,
                    files = make_inventory(payload),
                }, { sort_keys = true }) .. "\n"
                assert(posix.write_file(manifest_path, manifest_data))
                local digest = sha256.hex(manifest_data)
                return stage, digest
            end

            local stage1, d1 = make_stage("0.8.0", "from-0.8.0")
            proc.run({
                "/usr/bin/lua5.5", "-E", GROW_ENTRY,
                "transaction", "install", "--stage", stage1, "--digest", d1, "--root", root,
            }, { capture = true, check = true })

            -- Verify /usr/bin/{tam,tam-go,tam-grow,tam-wipe}, /usr/bin/tamlinux, /usr/share/doc/tamlinux became symlinks!
            T.ok(posix.is_link(root .. "/usr/bin/tam"))
            T.ok(posix.is_link(root .. "/usr/bin/tam-go"))
            T.ok(posix.is_link(root .. "/usr/bin/tam-grow"))
            T.ok(posix.is_link(root .. "/usr/bin/tam-wipe"))
            T.ok(posix.is_link(root .. "/usr/bin/tamlinux"))
            T.ok(posix.is_link(root .. "/usr/share/doc/tamlinux"))

            -- Verify tam run (forwarded) and tam-go run (direct) work against the grown cultivar bin directory.
            local run_env = {
                PATH = env.PATH,
                HOME = env.HOME,
                TAM_KNOWLEDGE_DIR = env.TAM_KNOWLEDGE_DIR,
                TAM_CULTIVAR_BIN = root .. "/" .. PAYLOAD_CURRENT .. "/bin",
            }
            local run_out = proc.run({
                root .. "/" .. PAYLOAD_CURRENT .. "/bin/tam", "run", "tam-hello",
            }, { env = run_env, capture = true, check = true }).stdout
            T.eq(trim(run_out), "from-0.8.0")
            local go_run_out = proc.run({
                root .. "/" .. PAYLOAD_CURRENT .. "/bin/tam-go", "run", "tam-hello",
            }, { env = run_env, capture = true, check = true }).stdout
            T.eq(trim(go_run_out), "from-0.8.0")

            -- Without that setting a copy in ~/.local/bin runs.
            if posix.geteuid() ~= 0 then
                local home = root .. "/run-home"
                proc.run({ "mkdir", "-p", home .. "/.local/bin" }, { check = true })
                posix.write_file(home .. "/.local/bin/tam-hello", "#!/bin/sh\necho mine\n")
                proc.run({ "chmod", "755", home .. "/.local/bin/tam-hello" }, { check = true })
                run_out = proc.run({ root .. "/" .. PAYLOAD_CURRENT .. "/bin/tam", "run", "tam-hello" }, {
                    env = { PATH = env.PATH, HOME = home, TAM_KNOWLEDGE_DIR = env.TAM_KNOWLEDGE_DIR },
                    capture = true, check = true }).stdout
                T.eq(trim(run_out), "mine")
            end

            -- 4. Upgrade to v2, then time rollback to v1 (must be fast symlink swap).
            local stage2, d2 = make_stage("0.8.2", "from-0.8.2")
            proc.run({
                "/usr/bin/lua5.5", "-E", GROW_ENTRY,
                "transaction", "install", "--stage", stage2, "--digest", d2, "--root", root,
            }, { capture = true, check = true })

            local t0 = posix.monotonic()
            proc.run({
                "/usr/bin/lua5.5", "-E", GROW_ENTRY,
                "transaction", "rollback", "--root", root,
            }, { capture = true, check = true })
            local elapsed_ms = (posix.monotonic() - t0) * 1000.0
            T.ok(elapsed_ms < 500.0, string.format("rollback took %.1f ms", elapsed_ms))
            T.eq(trim(assert(posix.read_file(root .. "/" .. PAYLOAD_CURRENT .. "/VERSION"))), "0.8.0")

            -- 5. Uninstall scion cleanly, then reinstall bud and verify tam uninstall --self.
            proc.run({
                "/usr/bin/lua5.5", "-E", GROW_ENTRY,
                "transaction", "uninstall", "--root", root,
            }, { capture = true, check = true })
            T.is_false(posix.lexists(root .. "/usr/bin/tam"))
            T.is_false(posix.lexists(root .. "/usr/bin/tam-go"))
            T.is_false(posix.lexists(root .. "/usr/bin/tam-grow"))
            T.is_false(posix.lexists(root .. "/usr/bin/tam-wipe"))
            T.is_false(posix.lexists(root .. "/usr/bin/tamlinux"))
            T.is_false(posix.lexists(root .. "/usr/share/doc/tamlinux"))
            T.is_false(posix.lexists(root .. "/etc/profile.d/tamlinux.sh"))

            -- Reinstall bud and self-uninstall using `tam uninstall --self --root`.
            proc.run({
                "/usr/bin/make", "-C", BUD_ROOT, "install-bud",
                "REPOS=" .. REPOS, "DESTDIR=" .. root,
            }, { capture = true, check = true })
            proc.run({
                root .. "/usr/bin/tam", "uninstall", "--self", "--root", root,
            }, { capture = true, check = true })
            T.is_false(posix.lexists(root .. "/usr/bin/tam"))
            T.is_false(posix.lexists(root .. "/usr/bin/tam-go"))
            T.is_false(posix.lexists(root .. "/usr/bin/tam-grow"))
            T.is_false(posix.lexists(root .. "/usr/bin/tam-wipe"))
            T.is_false(posix.lexists(root .. "/usr/share/doc/tamlinux"))
        end)
    end)
    posix.C.umask(old_umask)
    if not ok then error(err, 0) end
end)

if arg and arg[0] and arg[0]:match("test_bud_lifecycle%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
