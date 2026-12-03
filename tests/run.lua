#!/usr/bin/env luajit
-- tests/run.lua: Behavior checks for the tam command foundation, interactive
-- pager, search, man/info/tldr/archwiki, sandbox, and start menu.

local here = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
local root = here .. "/.."
package.path = root .. "/tools/lib/?.lua;" .. here .. "/?.lua;" .. here .. "/run_parts/?.lua;" .. package.path

local posix = require("posix")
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
base_env.TAM_HTML_RENDERER = nil
base_env.XDG_STATE_HOME = tmp .. "/state-default"
base_env.XDG_CACHE_HOME = tmp .. "/cache-default"
base_env.XDG_RUNTIME_DIR = tmp .. "/runtime-default"
base_env.TAM_LEVEL = nil

-- The command version is asserted here (checked by tools/check-repo.lua):
-- ^tam command 0.77.0
local EXPECTED_COMMAND_VERSION = "0.77.0"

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
    part1(H)
    part2(H)
    part3(H)
    part4(H)
end)

posix.rmtree(tmp)
if not ok then
    if tostring(err) ~= "__TEST_FAIL__" then
        io.stderr:write("FAIL: " .. tostring(err) .. "\n")
    end
    os.exit(1)
end
io.stdout:write("All tam tests passed.\n")
