-- gzip.lua: Thin FFI wrapper (tam-moon) for libz.so.1 gzFile API.
local ffi = require("ffi")

ffi.cdef[[
typedef void *gzFile;
gzFile gzopen(const char *path, const char *mode);
int gzread(gzFile file, void *buf, unsigned len);
int gzwrite(gzFile file, const void *buf, unsigned len);
int gzclose(gzFile file);
]]

local z = ffi.load("z")
local M = {}

function M.read_file(path)
    local gz = z.gzopen(path, "rb")
    if gz == nil then return nil, "gzopen failed: " .. path end
    local chunks = {}
    local buf = ffi.new("char[65536]")
    while true do
        local n = z.gzread(gz, buf, 65536)
        if n < 0 then
            z.gzclose(gz)
            return nil, "gzread failed: " .. path
        elseif n == 0 then
            break
        end
        chunks[#chunks + 1] = ffi.string(buf, n)
    end
    z.gzclose(gz)
    return table.concat(chunks)
end

function M.write_file(path, data)
    local gz = z.gzopen(path, "wb")
    if gz == nil then return false, "gzopen failed: " .. path end
    if #data > 0 then
        local n = z.gzwrite(gz, data, #data)
        if n ~= #data then
            z.gzclose(gz)
            return false, "gzwrite failed: " .. path
        end
    end
    z.gzclose(gz)
    return true
end

return M
