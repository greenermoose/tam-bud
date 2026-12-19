-- Durable file publication for the Grow transaction and session state.
local bit = require("bit")
local ffi = require("ffi")
local fs = require("tam.posix")
local json = require("tam.json")
local manifest = require("tam_grow.manifest")

ffi.cdef[[
unsigned int getuid(void);
unsigned int geteuid(void);
int fsync(int fd);
int syncfs(int fd);
void sync(void);
int link(const char *oldpath, const char *newpath);
]]

local M = {}
local C = ffi.C
M.private = tonumber("600", 8)
M.data = tonumber("644", 8)
M.directory = tonumber("755", 8)
local ficlone = 0x40049409

function M.read_json(path)
    local stat, err = fs.lstat(path)
    if not stat and err == 2 then return nil end
    assert(stat and stat.is_file, "Expected a regular JSON file: " .. path)
    return json.decode(assert(fs.read_file(path)))
end

local function close_after(fd, fn)
    local ok, result = pcall(fn, fd)
    local closed = C.close(fd)
    if not ok then error(result, 0) end
    assert(closed == 0, fs.strerror())
    return result
end

function M.sync_dir(path, no_follow)
    local flags = bit.bor(fs.O_RDONLY, fs.O_DIRECTORY, no_follow and fs.O_NOFOLLOW or 0)
    local fd = C.open(path, flags)
    assert(fd >= 0, path .. ": " .. fs.strerror())
    close_after(fd, function() assert(C.fsync(fd) == 0, path .. ": " .. fs.strerror()) end)
end

function M.sync_filesystem(path)
    local fd = C.open(path, bit.bor(fs.O_RDONLY, fs.O_DIRECTORY))
    assert(fd >= 0, path .. ": " .. fs.strerror())
    close_after(fd, function()
        if C.syncfs(fd) ~= 0 then
            assert(ffi.errno() == 38, path .. ": " .. fs.strerror())
            C.sync()
        end
    end)
end

function M.write_bytes(fd, bytes, length)
    local offset = 0
    local buffer = ffi.cast("const uint8_t *", bytes)
    while offset < length do
        local size = tonumber(C.write(fd, buffer + offset, length - offset))
        if size > 0 then
            offset = offset + size
        else
            assert(size < 0 and ffi.errno() == fs.EINTR, fs.strerror())
        end
    end
end

function M.tempdir(parent, prefix, fn)
    local path, reason = fs.mkdtemp(prefix, parent)
    assert(path, ("cannot create a directory in %s: %s"):format(tostring(parent), tostring(reason)))
    local ok, result = pcall(fn, path)
    local removed, detail = fs.rmtree(path)
    if not ok then error(result, 0) end
    assert(removed, detail)
    return result
end

local function populate(fd, mode, writer, sync)
    close_after(fd, function()
        writer(fd)
        assert(C.fchmod(fd, mode) == 0, fs.strerror())
        if sync then assert(C.fsync(fd) == 0, fs.strerror()) end
    end)
end

function M.write_file(path, mode, writer, options)
    options = options or {}
    local sync = options.sync ~= false
    local parent = fs.dirname(path)
    if options.direct then
        local flags = bit.bor(fs.O_WRONLY, fs.O_CREAT, fs.O_EXCL, fs.O_NOFOLLOW)
        local fd = C.open(path, flags, ffi.cast("mode_t", M.private))
        assert(fd >= 0, path .. ": " .. fs.strerror())
        local ok, reason = pcall(populate, fd, mode, writer, sync)
        if not ok then
            fs.unlink(path)
            error(reason, 0)
        end
    else
        local pattern = fs.join(parent, ".tamlinux-XXXXXX")
        local template = ffi.new("char[?]", #pattern + 1, pattern)
        local fd = C.mkstemp(template)
        assert(fd >= 0, path .. ": " .. fs.strerror())
        local temporary = ffi.string(template)
        local ok, reason = pcall(function()
            populate(fd, mode, writer, sync)
            assert(fs.rename(temporary, path))
        end)
        if not ok then
            fs.unlink(temporary)
            error(reason, 0)
        end
    end
    if sync then M.sync_dir(parent) end
end

function M.write(path, mode, bytes, options)
    M.write_file(path, mode, function(fd) M.write_bytes(fd, bytes, #bytes) end, options)
end

function M.write_json(path, value)
    M.write(path, M.data, manifest.encode(value))
end

function M.copy(origin, path, mode, options)
    local incoming = C.open(origin, bit.bor(fs.O_RDONLY, fs.O_NOFOLLOW))
    assert(incoming >= 0, origin .. ": " .. fs.strerror())
    close_after(incoming, function()
        M.write_file(path, mode, function(outgoing)
            if C.ioctl(outgoing, ficlone, ffi.cast("int", incoming)) == 0 then return end
            local buffer = ffi.new("uint8_t[65536]")
            while true do
                local size = tonumber(C.read(incoming, buffer, ffi.sizeof(buffer)))
                if size == 0 then break end
                if size < 0 then
                    assert(ffi.errno() == fs.EINTR, origin .. ": " .. fs.strerror())
                else
                    M.write_bytes(outgoing, buffer, size)
                end
            end
        end, options)
    end)
end

function M.atomic_symlink(path, target)
    if fs.is_link(path) and fs.readlink(path) == target then return false end
    local parent = fs.dirname(path)
    M.tempdir(parent, ".link-", function(temporary)
        local link = fs.join(temporary, fs.basename(path))
        assert(fs.symlink(target, link))
        assert(fs.rename(link, path))
    end)
    M.sync_dir(parent)
    return true
end

return M
