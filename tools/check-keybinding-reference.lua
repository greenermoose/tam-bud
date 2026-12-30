#!/usr/bin/env lua5.5
-- Check the Guide's keybinding reference against the shipped defaults (W75).
--
-- The shipped session defaults (tam-twig's
-- src/desktop/session/tam-pane.lua) generate most chords in loops, so
-- counting tp.bind lines understates the map. This checker instead
-- executes the defaults file under a stub `tp` and collects the exact
-- chords it registers, then verifies every chord named in a <code>
-- element on the reference page against that collected set, and the
-- page's stated keyboard/mouse bind counts against the collected
-- totals. Page chords are written in the source syntax (Meta+k); a
-- trailing tag digit (Meta+1 .. Meta+9) expands to the code:N key the
-- defaults generate for that tag.
--
-- Usage: check-keybinding-reference.lua --defaults FILE --page FILE

local function script_dir()
    local src = debug.getinfo(1, "S").source
    local p = src and src:match("^@(.*)$")
    if p then
        return p:match("^(.*)/[^/]+$") or "."
    end
    if arg and arg[0] then
        return arg[0]:match("^(.*)/[^/]+$") or "."
    end
    return "."
end

local DIR = script_dir()
local LIB_PATH = DIR .. "/lib/?.lua"
local TAM_PATHS = DIR .. "/../../libtam/lua/?.lua;"
    .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua;"
if not package.path:find(LIB_PATH, 1, true) then
    package.path = LIB_PATH .. ";" .. TAM_PATHS .. package.path
end

local posix = require("tam.posix")

local M = {}

function M.normalize(chord)
    local s = chord:gsub("%s+", ""):lower()
    -- A trailing single digit names a tag key: the defaults bind
    -- Meta+code:(tag+9), so Meta+1 is Meta+code:10.
    local prefix, digit = s:match("^(.+%+)(%d)$")
    if prefix and tonumber(digit) >= 1 and tonumber(digit) <= 9 then
        return prefix .. "code:" .. (tonumber(digit) + 9)
    end
    return s
end

local function decode_entities(text)
    return (text:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"')
        :gsub("&#39;", "'"):gsub("&amp;", "&"))
end

-- Execute the defaults file under a stub tp and collect its binds.
function M.load_defaults(path)
    local binds, mouse = {}, {}
    local function dispatcher()
        return setmetatable({}, { __call = function() return nil end })
    end
    local tp = {
        config = function() end,
        clear_binds = function() end,
        rule = function() end,
        read_file = function() return nil end,
        include = function() return true end,
        on = function() end,
        idle_power = function() end,
        capture = function() end,
        spawn = function() end,
        home = "",
        config_dir = "",
        focused_window = function() return nil end,
        bind = function(chord, _action, opts)
            binds[#binds + 1] = { chord = chord, desc = opts and opts.desc }
        end,
        mouse_bind = function(chord, _action, opts)
            mouse[#mouse + 1] = { chord = chord, desc = opts and opts.desc }
        end,
        dsp = setmetatable({}, { __index = function()
            return function() return dispatcher() end
        end }),
    }
    local env = {
        tp = tp, pairs = pairs, ipairs = ipairs, tostring = tostring,
        tonumber = tonumber, type = type, pcall = pcall, error = error,
        select = select, string = string, table = table, math = math,
    }
    local chunk, err = loadfile(path, "t", env)
    if not chunk then
        return nil, "cannot load defaults " .. tostring(path) .. ": " .. tostring(err)
    end
    local ok, rerr = pcall(chunk)
    if not ok then
        return nil, "defaults " .. tostring(path) .. " failed to run: " .. tostring(rerr)
    end
    return { binds = binds, mouse = mouse }
end

local SINGLE_KEYS = { print = true, f9 = true }

-- Chords named in <code> elements, in page order.
function M.page_chords(text)
    local chords = {}
    for code in decode_entities(text):gmatch("<code>([^<]*)</code>") do
        local n = M.normalize(code)
        if n:find("+", 1, true) or SINGLE_KEYS[n] or n:sub(1, 4) == "xf86" then
            chords[#chords + 1] = { raw = code, chord = n }
        end
    end
    return chords
end

function M.check(defaults_path, page_path)
    local loaded, err = M.load_defaults(defaults_path)
    if not loaded then
        return { err }
    end
    local page, perr = posix.read_file(page_path)
    if not page then
        return { "cannot read page " .. tostring(page_path) .. ": " .. tostring(perr) }
    end
    local known = {}
    for _, b in ipairs(loaded.binds) do known[M.normalize(b.chord)] = true end
    for _, b in ipairs(loaded.mouse) do known[M.normalize(b.chord)] = true end

    local errors = {}
    for _, c in ipairs(M.page_chords(page)) do
        if not known[c.chord] then
            errors[#errors + 1] = "page names chord <code>" .. c.raw
                .. "</code> which the shipped defaults do not bind"
        end
    end
    local decoded = decode_entities(page)
    local stated_kb = tonumber(decoded:match("(%d+) keyboard binds"))
    local stated_mouse = tonumber(decoded:match("(%d+) mouse binds"))
    if not stated_kb then
        errors[#errors + 1] = "page states no keyboard bind count"
    elseif stated_kb ~= #loaded.binds then
        errors[#errors + 1] = "page states " .. stated_kb
            .. " keyboard binds, defaults register " .. #loaded.binds
    end
    if not stated_mouse then
        errors[#errors + 1] = "page states no mouse bind count"
    elseif stated_mouse ~= #loaded.mouse then
        errors[#errors + 1] = "page states " .. stated_mouse
            .. " mouse binds, defaults register " .. #loaded.mouse
    end
    return errors
end

function M.main(args)
    local defaults, page = nil, nil
    local i = 1
    while i <= #args do
        if args[i] == "--defaults" and args[i + 1] then
            defaults = args[i + 1]; i = i + 2
        elseif args[i] == "--page" and args[i + 1] then
            page = args[i + 1]; i = i + 2
        else
            io.stderr:write("check-keybinding-reference: unexpected argument: " .. args[i] .. "\n")
            return 1
        end
    end
    if not defaults or not page then
        io.stderr:write("usage: check-keybinding-reference.lua --defaults FILE --page FILE\n")
        return 1
    end
    local errors = M.check(defaults, page)
    for _, e in ipairs(errors) do
        io.stderr:write("check-keybinding-reference: " .. e .. "\n")
    end
    return #errors > 0 and 1 or 0
end

if debug.getinfo(3) == nil and arg and arg[0] and arg[0]:match("[^/]+$") == "check-keybinding-reference.lua" then
    os.exit(M.main(arg))
end

return M
