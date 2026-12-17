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

local function hash_file(path, size)
    if size and size >= large_file_bytes then
        local result = proc.run({ "/usr/bin/sha256sum", "--", path }, { env = sha256_env, capture = true })
        if result.code == 0 then
            local digest = result.stdout:match("^([0-9a-f]+)%s")
            if digest and #digest == 64 then return digest end
        end
    end
    return assert(sha256.file(path))
end

function M.fingerprint(path)
    local info, err = fs.lstat(path)
    if not info and err == 2 then return nil end
    assert(info, path .. ": " .. fs.strerror(err))
    assert(info.is_file and bit.band(info.perm, forbidden_mode) == 0,
        "unexpected file type or mode: " .. path)
    return { info.perm, hash_file(path, info.size) }
end

function M.inventory(stage)
    assert(fs.is_dir(stage) and not fs.is_link(stage), "expected a staging directory: " .. stage)
    local entries = {}
    local function add(relative)
        local directory = fs.join(stage, relative)
        for _, name in ipairs(assert(fs.listdir(directory))) do
            local item = fs.join(relative, name)
            local path = fs.join(stage, item)
            local info = assert(fs.lstat(path))
            if info.is_dir then
                add(item)
            else
                assert(M.allowed(item), "path is outside the cultivar install locations: " .. item)
                entries[item] = assert(M.fingerprint(path))
            end
        end
    end
    add("")
    return entries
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
