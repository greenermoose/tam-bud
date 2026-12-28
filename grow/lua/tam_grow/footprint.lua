-- Count logical bytes per installed path. Debug sections never count as instructions.
local fs = require("tam.posix")
local json = require("tam.json")
local manifest = require("tam_grow.manifest")
local M = {}

-- Arch x86-64, 0.9.2, full Guide. Measured from the selected manifest.
M.baseline = { payload = 210019205, code = 12865902 }

local function instructions(file, size)
    -- ELF64 little-endian. Read only section headers, never execute the file.
    assert(file:read(2) == "\2\1" and size >= 64, "unsupported ELF header")
    assert(file:seek("set", 40))
    local offset, stride, count = string.unpack("<I8xxxxxxxxxxI2I2", assert(file:read(22)))
    assert(stride >= 64 and count > 0 and offset >= 64 and offset <= size - count * stride,
        "invalid ELF section table")
    local total = 0
    for i = 0, count - 1 do
        assert(file:seek("set", offset + i * stride + 8))
        local flags, _, start, length = string.unpack("<I8I8I8I8", assert(file:read(32)))
        if flags & 4 ~= 0 then
            assert(start >= 0 and length >= 0 and start <= size - length, "invalid executable section")
            total = total + length
        end
    end
    return total
end

function M.measure(root, receipt, owners)
    local report = { version = receipt.version, payload = 0, code = 0, count = 0, components = {} }
    for path, meta in pairs(receipt.files) do
        local file <close> = assert(io.open(fs.join(root, path), "rb"))
        local size = assert(file:seek("end"))
        assert(file:seek("set"))
        local magic = file:read(4) or ""
        local code = 0
        if magic == "\127ELF" then
            code = instructions(file, size)
        elseif magic:sub(1, 2) == "#!" or meta[1] & 0x49 ~= 0 or path:match("%.lua$")
            or path:match("%.js$") or path:match("%.sh$")
            or (path:find("/bash/", 1, true) and not path:match("/inputrc$")) then
            code = size
        end
        local name = owners[path] or "assembly"
        local part = report.components[name] or { payload = 0, code = 0 }
        part.payload, part.code = part.payload + size, part.code + code
        report.components[name] = part
        report.payload, report.code = report.payload + size, report.code + code
        report.count = report.count + 1
    end
    return report
end

function M.stage(path)
    local stage = assert(fs.realpath(path), "missing stage: " .. path)
    local receipt = manifest.verified_stage(stage, fs.basename(stage))
    -- Attribution is advisory. Recompute both totals from the verified files.
    local index = fs.join(stage, "owners.json")
    local owners = {}
    if fs.is_file(index) and not fs.is_link(index) then
        for path, name in pairs(json.decode(assert(fs.read_file(index)))) do
            if receipt.components[name] then owners[path] = name end
        end
    end
    return M.measure(fs.join(stage, "payload"), receipt, owners)
end

function M.compare(report, before)
    report.delta = { payload = report.payload - before.payload, code = report.code - before.code }
    if before.components then
        for name in pairs(before.components) do
            report.components[name] = report.components[name] or { payload = 0, code = 0 }
        end
        for name, part in pairs(report.components) do
            local old = before.components[name] or { payload = 0, code = 0 }
            part.delta = { payload = part.payload - old.payload, code = part.code - old.code }
        end
    end
    return report.delta.payload < 0 and report.delta.code < 0
end

function M.print(report)
    local names = {}
    for name in pairs(report.components) do names[#names + 1] = name end
    table.sort(names)
    local function row(name, item)
        local change = item.delta and ("  %+12d %+12d"):format(item.delta.payload, item.delta.code) or ""
        print(("%-19s %12d %12d%s"):format(name, item.payload, item.code, change))
    end
    print("Bytes                    payload         code      change P     change C")
    for _, name in ipairs(names) do row(name, report.components[name]) end
    row("Total " .. report.version, report)
end

return M
