local T = require("tam_test")
local P = require("tam_test.process")
package.path = "grow/lua/?.lua;../libtam/lua/?.lua;/usr/share/tamlinux/lua/?.lua;" .. package.path
local size = require("tam_grow.footprint")
local preflight = require("tam_grow.preflight")
local S = T.suite("Grow size")

S.test("counts files once and keeps component changes separate from the gate", function()
    T.with_tempdir(function(dir)
        P.write(dir .. "/init.lua", "return 1")
        P.write(dir .. "/data", "123")
        P.write(dir .. "/command", "#!/bin/sh\n")
        local files = { ["init.lua"] = {420}, data = {420}, command = {493} }
        local report = size.measure(dir, { files = files }, { command = "shell" })
        T.eq(report.payload, 21)
        T.eq(report.code, 18)
        T.eq(report.count, 3)
        T.eq(size.compare(report, {payload=22, code=18}), false)
        T.eq(size.compare(report, {payload=21, code=19}), false)
        T.eq(size.compare(report, {payload=22, code=19, components={old={payload=3, code=1}}}), true)
        T.eq(report.components.old.delta.code, -1)
        T.eq(report.components.shell.delta.payload, 10)
        P.write(dir .. "/command", "\127ELF")
        T.eq(pcall(size.measure, dir, {files=files}, {}), false)
    end)
end)

S.test("native code excludes data and debug sections", function()
    local report = size.measure("/usr/bin", {files={lua={493}}}, {})
    T.ok(report.code > 0 and report.code < report.payload)
end)

S.test("feature checks follow the stage, including older receipts", function()
    T.eq(preflight.feature_packages({files={}}), {})
    local files = {}
    for _, command in ipairs({"tam-taos", "tam-clif-fetch", "tam-pkg-install"}) do
        files["usr/lib/tamlinux/current/bin/" .. command] = {493}
    end
    local packages = preflight.feature_packages({files=files})
    table.sort(packages)
    T.eq(packages, {"fzf", "isync", "poppler-glib"})
end)

return S
