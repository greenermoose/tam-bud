#!/usr/bin/lua5.5 -E
local home = os.getenv("HOME") or ""
package.cpath = (home ~= "" and (home .. "/.local/lib/lua/5.5/?.so;") or "")
    .. "/usr/lib/lua/5.5/?.so;/usr/lib/tamlinux/grow/lua/?.so"
-- On a first installation the user who builds has these modules in ~/.local,
-- but root has none yet. As a last resort, use the ones root is installing.
for i = 1, #arg - 1 do
    if arg[i] == "--stage" then
        package.cpath = package.cpath .. ";" .. arg[i + 1] .. "/payload/usr/lib/lua/5.5/?.so"
    end
end
local ffi = require("ffi")
ffi.cdef[[
char *realpath(const char *, char *);
void free(void *);
]]
local canonical = assert(ffi.C.realpath(arg[0], nil), "cannot resolve the Grow entry point")
local script = ffi.string(canonical)
ffi.C.free(canonical)
local directory = assert(script:match("^(.+)/[^/]+$"))
package.path = directory .. "/lua/?.lua;"
    .. directory .. "/../../../share/tamlinux/lua/?.lua;"
    .. directory .. "/../build/bootstrap/lib/lua/?.lua;"
    .. directory .. "/../../libtam/lua/?.lua;"
    .. (home ~= "" and (home .. "/.local/share/tamlinux/lua/?.lua;") or "")
    .. "/usr/share/tamlinux/lua/?.lua"

local main = require("tam_grow.main")
local ok, detail = pcall(main.run, arg, directory, script)
if not ok then
    local label = arg[1] == "transaction" and "Tamlinux source install" or arg[1] == "chop" and "tam chop" or "tam grow"
    io.stderr:write(label, ": ", tostring(detail):gsub("^[^\n]+%.lua:%d+: ", ""), "\n")
    os.exit(1)
end
