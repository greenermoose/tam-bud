-- The on-disk staging manifest shared by builders and transactions.
local bit = require("bit")
local fs = require("tam.posix")
local json = require("tam.json")
local proc = require("tam.proc")
local sha256 = require("tam.sha256")

local M = { floor = "0.7.27" }

function M.supported(version)
    if type(version) ~= "string" then return false end
    local major, minor, patch = version:match("^(%d+)%.(%d+)%.(%d+)$")
    if not major or version:find("^0%d") or version:find("%.0%d") then return false end
    return tonumber(major) > 0 or tonumber(minor) > 7 or (minor == "7" and tonumber(patch) >= 27)
end

function M.require_supported(version)
    assert(M.supported(version), "Tamlinux " .. M.floor .. " or newer required, got " .. tostring(version))
end

M.payload_current = "usr/lib/tamlinux/current"

local placements = {
    "etc/profile.d", "usr/lib/issue.d", "usr/lib/environment.d", "usr/lib/modprobe.d",
    "usr/lib/NetworkManager/conf.d", "usr/lib/sysctl.d", "usr/lib/systemd",
    "usr/lib/tmpfiles.d", "usr/share/applications/tamlinux",
    "usr/share/fontconfig", "usr/share/fonts/tamlinux", "usr/share/libalpm/hooks",
    "usr/share/man", "usr/share/polkit-1/actions", "usr/share/tamlinux/lua", M.payload_current,
}
local standalone = {
    ["usr/lib/lua/5.5/bit.so"] = true,
    ["usr/lib/lua/5.5/ffi.so"] = true,
    ["usr/lib/tamlinux/browser-policy-exec"] = true,
    ["usr/share/terminfo/t/tam-last"] = true,
    ["usr/share/terminfo/t/tam-last-direct"] = true,
    ["usr/share/wayland-sessions/tam-pane.desktop"] = true,
    ["usr/share/xdg-desktop-portal/portals/tamlinux.portal"] = true,
    ["usr/share/xdg-desktop-portal/tam-pane-portals.conf"] = true,
}
local forbidden_mode = tonumber("7022", 8)
local execute_bits = tonumber("111", 8)

function M.allowed(relative)
    if type(relative) ~= "string" or relative:sub(1, 1) == "/"
        or relative:find("%z") or ("/" .. relative .. "/"):find("/../", 1, true) then
        return false
    end
    if standalone[relative] then return true end
    for _, base in ipairs(placements) do
        if relative:sub(1, #base + 1) == base .. "/" then return true end
    end
    return false
end

local sha256_env = { PATH = "/usr/bin:/bin", LC_ALL = "C.UTF-8" }
local large_file_bytes = 65536
local hash_batch = 256

-- Hash many files with few processes. sha256sum prints one line per file in
-- the order given. It escapes names with a backslash or a newline, so those,
-- and any batch it cannot finish, go through the Lua code.
function M.hash_files(paths)
    local digests, plain = {}, {}
    for _, path in ipairs(paths) do
        if not path:find("[\\\n]") then plain[#plain + 1] = path end
    end
    for first = 1, #plain, hash_batch do
        local argv = { "/usr/bin/sha256sum", "--" }
        table.move(plain, first, math.min(first + hash_batch - 1, #plain), 3, argv)
        local result = proc.run(argv, { env = sha256_env, capture = true })
        if result.code == 0 then
            local index = first
            for digest, path in result.stdout:gmatch("(%x+) [ *]([^\n]*)\n") do
                if #digest == 64 and path == plain[index] then digests[path] = digest end
                index = index + 1
            end
        end
    end
    for _, path in ipairs(paths) do
        digests[path] = digests[path] or assert(sha256.file(path))
    end
    return digests
end

local function checked_info(path)
    local info, err = fs.lstat(path)
    if not info and err == 2 then return nil end
    assert(info, path .. ": " .. fs.strerror(err))
    assert(info.is_file and bit.band(info.perm, forbidden_mode) == 0,
        "unexpected file type or mode: " .. path)
    return info
end

function M.fingerprint(path)
    local info = checked_info(path)
    if not info then return nil end
    local digest = info.size >= large_file_bytes and M.hash_files({ path })[path] or assert(sha256.file(path))
    return { info.perm, digest }
end

-- Fingerprint every file below a directory, keyed by relative path. accept
-- may reject a path before anything is read.
function M.fingerprints(directory, accept)
    local relatives, paths, modes = {}, {}, {}
    local function add(relative)
        for _, name in ipairs(assert(fs.listdir(fs.join(directory, relative)))) do
            local item = fs.join(relative, name)
            local path = fs.join(directory, item)
            if assert(fs.lstat(path)).is_dir then
                add(item)
            else
                if accept then accept(item) end
                relatives[#relatives + 1], paths[#paths + 1] = item, path
                modes[#modes + 1] = assert(checked_info(path), path .. " disappeared").perm
            end
        end
    end
    add("")
    local digests, entries = M.hash_files(paths), {}
    for i, item in ipairs(relatives) do
        local path = paths[i]
        entries[item] = { modes[i], digests[path] }
    end
    return entries
end

function M.inventory(stage)
    assert(fs.is_dir(stage) and not fs.is_link(stage), "expected a staging directory: " .. stage)
    return M.fingerprints(stage, function(item)
        assert(M.allowed(item), "path is outside the cultivar install locations: " .. item)
    end)
end

function M.clipboard_problems(receipt)
    local problems = {}
    if (receipt.components or {})["tam-twig"] then
        for _, name in ipairs({ "tam-copy", "tam-paste", "wl-copy", "wl-paste" }) do
            local file = receipt.files[M.payload_current .. "/bin/" .. name]
            if not file or bit.band(file[1], execute_bits) == 0 then
                problems[#problems + 1] = "tam-twig did not stage an executable " .. name
            end
        end
    end
    return problems
end

function M.encode(value)
    return json.encode(value, { sort_keys = true, ensure_ascii = true }) .. "\n"
end

function M.same_files(first, second)
    for path, entry in pairs(first) do
        local other = second[path]
        if type(other) ~= "table" or #other ~= 2 or other[1] ~= entry[1] or other[2] ~= entry[2] then
            return false
        end
    end
    for path in pairs(second) do
        if first[path] == nil then return false end
    end
    return true
end

function M.verified_stage(stage, digest)
    assert(type(digest) == "string" and #digest == 64 and digest:match("^[a-f0-9]+$")
        and not fs.is_link(stage), "a stage and its SHA-256 manifest digest are required")
    local path = fs.join(stage, "manifest.json")
    local fingerprint = assert(M.fingerprint(path), "stage manifest is missing")
    local data = assert(fs.read_file(path))
    assert(fingerprint[2] == digest and sha256.hex(data) == digest, "stage manifest changed")
    local receipt = json.decode(data)
    assert(type(receipt.files) == "table" and next(receipt.files)
        and M.same_files(M.inventory(fs.join(stage, "payload")), receipt.files),
        "stage files differ from the manifest")
    local problems = M.clipboard_problems(receipt)
    assert(#problems == 0, table.concat(problems, "\n"))
    return receipt
end

return M
