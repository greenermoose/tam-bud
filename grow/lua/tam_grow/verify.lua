-- Verify an installed source cultivar as the regular user.
local bit = require("bit")
local components = require("tam_grow.components")
local fs = require("tam.posix")
local files = require("tam_grow.files")
local manifest = require("tam_grow.manifest")
local preflight = require("tam_grow.preflight")
local transaction = require("tam_grow.transaction")

local M = {}
local read_ok, execute_ok = 4, 1
local execute_bits = tonumber("111", 8)

local function trim(text)
    return (text:match("^%s*(.-)%s*$"))
end

local function read(path)
    return assert(fs.read_file(path))
end

local function accessible(path, mode)
    return fs.is_file(path) and fs.C.access(path, mode) == 0
end

local function sorted_names(values)
    local keys = {}
    for key in pairs(values) do keys[#keys + 1] = key end
    table.sort(keys)
    return keys
end

local function extends(out, values)
    for _, value in ipairs(values) do out[#out + 1] = value end
end

function M.cursor_problems(root)
    local icons = fs.join(root, "usr/share/icons")
    local index = fs.join(icons, "default/index.theme")
    local themes = {}
    if accessible(index, read_ok) then
        for line in read(index):gmatch("[^\n]+") do
            local value = trim(line):match("^Inherits=(.*)$")
            for theme in (value or ""):gmatch("[^,]+") do
                local cleaned = trim(theme)
                if cleaned ~= "" then themes[#themes + 1] = cleaned end
            end
        end
    end
    if #themes == 0 then themes = { "Adwaita" } end
    for _, theme in ipairs(themes) do
        if accessible(fs.join(icons, theme, "cursors/left_ptr"), read_ok) then return {} end
    end
    return { ("default cursor theme chain (%s) has no readable cursors/left_ptr"):format(table.concat(themes, ", ")) }
end

local function diagnostic_string(text)
    local quote = text:find("'", 1, true) and not text:find('"', 1, true) and '"' or "'"
    return quote .. text:gsub("[\\\r\n\t" .. quote .. "]", {
        ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t", [quote] = "\\" .. quote,
    }) .. quote
end

function M.notes_problems(root)
    local runtime = fs.join(root, manifest.payload_current)
    local version_file = fs.join(runtime, "VERSION")
    local bundle = fs.join(runtime, "BUNDLE")
    local notes = fs.join(runtime, "share/tamlinux/version-notes.txt")
    local version
    if accessible(version_file, read_ok) then
        version = trim(read(version_file))
    elseif accessible(bundle, read_ok) then
        version = ("\n" .. read(bundle)):match("\nversion ([^\n]*)")
        if version then version = trim(version) end
    else
        return { "missing or unreadable runtime identity: " .. version_file }
    end
    if not version or version == "" then
        return { "missing version in " .. (fs.exists(version_file) and version_file or bundle) }
    end
    if not accessible(notes, read_ok) then return { "missing or unreadable version notes: " .. notes } end
    local bytes = read(notes)
    local header, body = bytes:match("^([^\r\n]*)\r?\n?(.*)$")
    local expected = "Tamlinux " .. version .. " version notes"
    if trim(header) ~= expected then
        return { ("version notes header is %s, expected %s")
            :format(diagnostic_string(bytes == "" and "<empty>" or header), diagnostic_string(expected)) }
    end
    if trim(body) == "" then return { "version notes body is empty in " .. notes } end
    -- Versions built before 0.122.0 have no list.
    local list = fs.join(runtime, "share/tamlinux/components.json")
    if not fs.exists(list) then return {} end
    if not accessible(list, read_ok) then return { "unreadable component list: " .. list } end
    return components.problems(read(list), version)
end

function M.terminal_problems(root)
    local problems = {}
    for _, name in ipairs({ "tam-last", "tam-launch-terminal" }) do
        local relative = manifest.payload_current .. "/bin/" .. name
        if not accessible(fs.join(root, relative), execute_ok) then
            problems[#problems + 1] = "terminal command not executable: /" .. relative
        end
    end
    return problems
end

function M.browser_problems(root)
    if not accessible(fs.join(root, "usr/bin/chromium"), execute_ok) then
        return { "default browser command not executable: /usr/bin/chromium" }
    end
    return {}
end

function M.man_problems(root)
    local profile = fs.join(root, "etc/profile.d/tamlinux.sh")
    if accessible(profile, read_ok) and not read(profile):find("/usr/lib/tamlinux/current/bin", 1, true) then
        return { "profile drop-in does not expose cultivar bin for man-db discovery: " .. profile }
    end
    local pages = fs.join(root, manifest.payload_current, "share/man")
    if fs.is_dir(pages) then
        for _, page in ipairs(fs.walk_files(pages, { include_links = true })) do
            if fs.is_file(page.path) and not accessible(page.path, read_ok) then
                return { "cultivar manual page is unreadable: " .. page.path }
            end
        end
    end
    return {}
end

function M.permission_problems(system)
    if fs.exists(system.pending) then return { "unfinished source transaction present: " .. system.pending } end
    local digest = system:current().current
    if not digest then return { "no active source installation recorded in " .. system.active } end
    local path = system:manifest_path(digest)
    if not accessible(path, read_ok) then return { "active manifest is unreadable by current user: " .. path } end
    local receipt, problems = assert(files.read_json(path)), {}
    if not fs.is_dir(system.runtime) or fs.C.access(system.runtime, bit.bor(read_ok, execute_ok)) ~= 0 then
        problems[#problems + 1] = "active runtime is not readable/traversable: " .. system.runtime
    end
    for _, item in ipairs(transaction.cultivar_links) do
        local link = fs.join(system.root, item[1])
        if not fs.is_link(link) or fs.readlink(link) ~= item[2] then
            problems[#problems + 1] = "cultivar symlink missing or unexpected: " .. link
        end
    end
    for _, relative in ipairs(sorted_names(receipt.files or {})) do
        local mode = receipt.files[relative][1]
        local need = bit.band(mode, execute_bits) ~= 0 and bit.bor(read_ok, execute_ok) or read_ok
        local target = fs.join(system.root, relative)
        if not accessible(target, need) then
            problems[#problems + 1] = "installed path unreadable or not executable: " .. target
            if #problems >= 20 then
                problems[#problems + 1] = "... (more permission errors omitted)"
                break
            end
        end
    end
    return problems
end

function M.session_problems(system)
    local problems = {}
    for _, name in ipairs({ "tam-pane", "tam-keys", "tam-dock" }) do
        local binary = fs.join(system.runtime, "bin", name)
        if fs.exists(binary) and not accessible(binary, execute_ok) then
            problems[#problems + 1] = ("packaged %s binary is not executable: %s"):format(name, binary)
        end
    end
    local stock = preflight.detect_rootstock(system.root)
    local non_systemd = stock == "alpine-openrc" or stock == "void-runit" or stock == "gentoo-openrc"
    local session = non_systemd and fs.join(system.runtime, "share/tamlinux/session/session-owner.lua")
        or fs.join(system.root, "usr/lib/systemd/user/tam-pane-session.target")
    local native = fs.is_file(session)
    if native then
        local commands = { "tam-app", "xdg-desktop-portal-tamlinux", "tam-capture-portal-picker" }
        -- Alpine and Void have no GTK portal, so their file picker is ours.
        if stock == "alpine-openrc" or stock == "void-runit" then
            commands[#commands + 1] = "tam-file-portal-picker"
        elseif not non_systemd and preflight.native_browser(system.root) then
            commands[#commands + 1] = "tam-file-portal-picker"
            commands[#commands + 1] = "tam-input"
        end
        for _, name in ipairs(commands) do
            local path = fs.join(system.runtime, "bin", name)
            if not accessible(path, execute_ok) then
                problems[#problems + 1] = "missing native session executable: " .. path
            end
        end
        for _, name in ipairs({ "portals/tamlinux.portal", "tam-pane-portals.conf" }) do
            local path = fs.join(system.root, "usr/share/xdg-desktop-portal", name)
            if not fs.is_file(path) then problems[#problems + 1] = "missing native portal registration: " .. path end
        end
    end
    if system.root == "/" then
        local config = os.getenv("XDG_CONFIG_HOME")
        if not config or config == "" then config = fs.join(assert(os.getenv("HOME")), ".config") end
        local settings = { "tamlinux/session/tam-pane.lua" }
        if not native then
            problems[#problems + 1] = non_systemd and "missing session owner: " .. session or "missing tam-pane session target"
        end
        for _, relative in ipairs(settings) do
            local target = fs.join(config, relative)
            if accessible(target, read_ok) and read(target):find("/nix/store/", 1, true) then
                problems[#problems + 1] = "session setting still references retired runtime: " .. target
            end
        end
    end
    return problems
end

local exec_keys = {
    ExecStart = true, ExecStartPre = true, ExecStartPost = true,
    ExecReload = true, ExecStop = true, ExecStopPost = true,
}

-- Where systemd finds a program given by name. A personal folder ("%h/...") may
-- be empty, so the packaged command must be there too.
local function find_program(root, name, search)
    for dir in (search or "/usr/local/bin:/usr/bin"):gmatch("[^:]+") do
        -- /usr/bin/tamlinux links to the commands of the running system.
        if dir:sub(1, 1) == "/" and dir ~= "/usr/bin/tamlinux" then
            local path = fs.join(root, dir:sub(2), name)
            if accessible(path, execute_ok) then return path end
        end
    end
    return nil
end

function M.unit_problems(root, receipt, check_foreign)
    local problems = {}
    local stranded = manifest.payload_current .. "/share/systemd/"
    for _, name in ipairs(sorted_names(receipt.files or {})) do
        if name:sub(1, #stranded) == stranded then
            problems[#problems + 1] = "systemd unit staged outside systemd's search path: /" .. name
        elseif name:match("^usr/lib/systemd/user/[^/]+%.service$") then
            local path = fs.join(root, name)
            if fs.is_file(path) then
                local guarded, programs, search = {}, {}, nil
                for line in read(path):gmatch("[^\n]+") do
                    local key, value = trim(line):match("^([^=]+)=(.*)$")
                    if key then
                        key, value = trim(key), trim(value)
                        if key == "ConditionPathExists" and value:sub(1, 1) == "/" then
                            guarded[value] = true
                        elseif key == "ExecSearchPath" then
                            search = value
                        elseif exec_keys[key] then
                            local program = value:match("^[-@:+!|]*(%S+)")
                            if program then programs[#programs + 1] = program end
                        end
                    end
                end
                for _, program in ipairs(programs) do
                    local cultivar = program:sub(1, 18) == "/usr/lib/tamlinux/"
                    if program:sub(1, 1) ~= "/" then
                        if not find_program(root, program, search) then
                            problems[#problems + 1] = ("user unit %s runs a missing program: %s")
                                :format(fs.basename(name), program)
                        end
                    elseif cultivar or check_foreign ~= false then
                        local installed = fs.join(root, program:sub(2))
                        local optional_absent = not cultivar and guarded[program] and not fs.exists(installed)
                        if not optional_absent and not accessible(installed, execute_ok) then
                            problems[#problems + 1] = ("user unit %s runs a missing program: %s")
                                :format(fs.basename(name), program)
                        end
                    end
                end
            end
        end
    end
    return problems
end

function M.verify_root(root, check_runtime)
    local system = transaction.new(root)
    local problems = M.permission_problems(system)
    for _, check in ipairs({ M.cursor_problems, M.notes_problems, M.terminal_problems, M.browser_problems, M.man_problems }) do
        extends(problems, check(root))
    end
    local receipt = system:manifest(system:current().current)
    extends(problems, manifest.clipboard_problems(receipt))
    extends(problems, M.unit_problems(root, receipt, check_runtime))
    if check_runtime ~= false then
        extends(problems, preflight.runtime_problems(root, preflight.feature_packages(receipt)))
    end
    extends(problems, M.session_problems(system))
    return problems
end

return M
