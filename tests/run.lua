#!/usr/bin/env lua5.5
-- tests/run.lua TAM [PART]: Behavior checks for the tam command foundation, interactive
-- pager, search, man/info/tldr/archwiki, sandbox, and start menu.

local here = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
local root = here .. "/.."
package.path = root .. "/tools/lib/?.lua;" .. root .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. here .. "/?.lua;" .. here .. "/run_parts/?.lua;" .. package.path

local posix = require("tam.posix")
local helpers = require("helpers")

root = posix.realpath(root) or posix.abspath(root)
here = posix.join(root, "tests")

local TAM = posix.abspath(arg[1] or posix.join(root, "build/tam-test"))
local knowledge = os.getenv("TAM_TEST_KNOWLEDGE_DIR") or posix.join(root, "knowledge")
local tmp = assert(posix.mkdtemp("tam-run-"))

local base_env = posix.environ()
base_env.TAM_KNOWLEDGE_DIR = knowledge
base_env.TERM = "xterm-256color"
base_env.NO_COLOR = nil
base_env.XDG_STATE_HOME = tmp .. "/state-default"
base_env.XDG_CACHE_HOME = tmp .. "/cache-default"
base_env.XDG_RUNTIME_DIR = tmp .. "/runtime-default"
base_env.TAM_LEVEL = nil

-- The command version is asserted here (checked by tools/check-repo.lua):
-- ^tam command 0.126.0
local EXPECTED_COMMAND_VERSION = "0.126.0"

local H = helpers.new({
    TAM = TAM,
    root = root,
    here = here,
    knowledge = knowledge,
    tmp = tmp,
    base_env = base_env,
    EXPECTED_COMMAND_VERSION = EXPECTED_COMMAND_VERSION,
})

local ok, err = pcall(function()
    local part1 = require("part1_cli")
    local part2 = require("part2_pty")
    local part3 = require("part3_search_man")
    local part4 = require("part4_docs_sandbox")
    -- The parts share nothing, so make runs them beside each other.
    local parts = { cli = part1, pty = part2, search = part3, docs = part4 }
    local only = arg[2]
    assert(not only or parts[only] or only == "views", "unknown part: " .. tostring(only))
    for _, name in ipairs({ "cli", "pty", "search", "docs" }) do
        if not only or only == name then parts[name](H) end
    end
    if only and only ~= "views" then return end

    -- HTML template override & fallback integration test
    local tmpl_dir = tmp .. "/custom-templates"
    assert(posix.makedirs(tmpl_dir))
    assert(posix.write_file(tmpl_dir .. "/paths.html", table.concat({
        "<!DOCTYPE html><html><head><title>Custom Paths</title></head><body>",
        "<h1>Custom Template Banner</h1>",
        "{{ paths_start_here }}",
        "<p>Typo check: {{ unknown_placeholder }}</p>",
        "</body></html>",
    }, "\n")))
    local env_t = {}
    for k, v in pairs(base_env) do env_t[k] = v end
    env_t.TAM_TEMPLATES_DIR = tmpl_dir
    local r_custom = H.run({ TAM, "show", "paths", "--pipe" }, { env = env_t })
    H.assert_ok(r_custom, "custom paths template exits 0")
    H.assert_has(r_custom.stdout, "Custom Template Banner", "custom template banner rendered")
    H.assert_has(r_custom.stdout, "{{ unknown_placeholder }}", "unknown placeholder stays visible")
    local env_fb = {}
    for k, v in pairs(base_env) do env_fb[k] = v end
    env_fb.TAM_TEMPLATES_DIR = tmp .. "/nonexistent-templates"
    local r_fb = H.run({ TAM, "show", "paths", "--pipe" }, { env = env_fb })
    H.assert_ok(r_fb, "default/fallback paths view exits 0")
    H.assert_has(r_fb.stdout, "Learning paths are short courses", "default paths intro restored")
    H.pass("HTML templates: TAM_TEMPLATES_DIR override, unknown placeholder visibility, and fallback")

    -- B9: tam look warns when nouveau atomic parameter is unreadable without root
    local b9_sys = tmp .. "/b9-sysfs"
    assert(posix.makedirs(b9_sys .. "/sys/class/drm/card0"))
    assert(posix.makedirs(b9_sys .. "/sys/module/nouveau/parameters"))
    assert(posix.makedirs(b9_sys .. "/usr/lib/modprobe.d"))
    assert(posix.write_file(b9_sys .. "/sys/class/drm/card0/driver", "nouveau\n"))
    local b9_atomic = b9_sys .. "/sys/module/nouveau/parameters/atomic"
    assert(posix.write_file(b9_atomic, "0\n"))
    H.run({ "chmod", "000", b9_atomic })
    local b9_can_read = pcall(posix.read_file, b9_atomic)
    if b9_can_read then
        os.remove(b9_atomic)
    end
    local env_b9 = {}
    for k, v in pairs(base_env) do env_b9[k] = v end
    env_b9.TAM_HARDWARE_SYSFS_ROOT = b9_sys
    local r_b9_none = H.run({ TAM, "look", "--pipe" }, { env = env_b9 })
    H.assert_ok(r_b9_none, "tam look exits 0 with unreadable nouveau atomic")
    H.assert_has(r_b9_none.stdout, "[warn] graphics_setup:", "tam look warns on unreadable nouveau atomic")
    H.assert_has(r_b9_none.stdout, "could not be read without root", "tam look explains unreadable nouveau atomic")

    assert(posix.write_file(b9_sys .. "/usr/lib/modprobe.d/50-tamlinux-nouveau.conf", "options nouveau atomic=1\n"))
    local r_b9_mp = H.run({ TAM, "look", "--pipe" }, { env = env_b9 })
    H.assert_ok(r_b9_mp, "tam look exits 0 with modprobe.d nouveau atomic=1")
    H.assert_has(r_b9_mp.stdout, "[warn] graphics_setup:", "tam look warns when only modprobe.d requests atomic=1")
    H.assert_has(r_b9_mp.stdout, "initramfs", "tam look notes initramfs caveat for modprobe.d")
    if posix.is_file(b9_atomic) then
        H.run({ "chmod", "600", b9_atomic })
    end
    H.pass("tam look: warns when nouveau atomic parameter is unreadable without root (B9)")
end)

posix.rmtree(tmp)
if not ok then
    if tostring(err) ~= "__TEST_FAIL__" then
        io.stderr:write("FAIL: " .. tostring(err) .. "\n")
    end
    os.exit(1)
end
io.stdout:write("All tam tests passed.\n")
