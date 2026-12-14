#!/usr/bin/env luajit
-- Unit tests for tools/report-component-coverage.lua (plan 26 W1).

local src = debug.getinfo(1, "S").source:match("^@(.*)$") or arg[0]
local tests_dir = src:match("^(.*)/[^/]+$") or "."
local REPO = tests_dir == "." and ".." or (tests_dir:match("^(.*)/[^/]+$") or ".")
package.path = REPO .. "/tools/lib/?.lua;" .. REPO .. "/tools/?.lua;" .. REPO .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local json = require("tam.json")
local T = require("test")
local mod = dofile(posix.join(REPO, "tools/report-component-coverage.lua"))

local S = T.suite("test_component_coverage")

local function write(path, text)
    posix.makedirs(posix.dirname(path))
    assert(posix.write_file(path, text))
end

local function with_fixture(fn)
    T.with_tempdir(function(tmp)
        local tam = posix.join(tmp, "tam")
        local product = posix.join(tmp, "tamlinux")
        write(posix.join(tam, "knowledge/index.html"), "<html><body>Guide</body></html>\n")
        write(posix.join(tam, "tools/component-coverage-exemptions.tsv"), "# id\tkind\treason\tdate\n")
        write(posix.join(product, "src/commands/tam-demo/README"), "demo\n")
        write(posix.join(product, "src/commands/tam-hidden-helper/README"), "helper\n")
        write(posix.join(product, "src/desktop/plugins/fred.demo/manifest.json"), "{}\n")
        write(posix.join(product, "src/desktop/session/hypr/tamlinux/bindings/tiling.lua"), "-- binds\n")
        fn(tmp, tam, product)
    end)
end

S.test("inventory kinds", function()
    with_fixture(function(root, _, product)
        write(posix.join(root, "tamlinux-tools/src/tam-bundle/main.c"), "int main(void){return 0;}\n")
        write(posix.join(root, "tamlinux-tools/src/tam-journal.c"), "int main(void){return 0;}\n")
        local rows = mod.inventory(product, posix.join(root, "tamlinux-tools"))
        local ids = {}
        for i = 1, #rows do ids[rows[i].id] = rows[i].kind end
        T.eq(ids["tam-demo"], "command")
        T.eq(ids["fred.demo"], "plugin")
        T.eq(ids["tiling.lua"], "bindings")
        T.eq(ids["tam-bundle"], "tool")
        T.eq(ids["tam-journal"], "tool")
    end)
end)

S.test("inventory includes sibling tam-twig (D303)", function()
    with_fixture(function(root, _, product)
        local twig = posix.join(root, "tam-twig")
        write(posix.join(twig, "src/commands/tam-twig-demo/README"), "demo\n")
        write(posix.join(twig, "src/desktop/plugins/fred.twig/manifest.json"), "{}\n")
        T.eq(mod.resolve_twig(product), posix.realpath(twig))
        local rows = mod.inventory(product, nil)
        local source = {}
        for i = 1, #rows do source[rows[i].kind .. ":" .. rows[i].id] = rows[i].source end
        T.eq(source["command:tam-demo"], "src/commands/tam-demo")
        T.eq(source["command:tam-twig-demo"], "../tam-twig/src/commands/tam-twig-demo")
        T.eq(source["plugin:fred.twig"], "../tam-twig/src/desktop/plugins/fred.twig")
    end)
end)

S.test("tamlinux-tools coverage and gap", function()
    with_fixture(function(root, tam, product)
        write(posix.join(root, "tamlinux-tools/src/tam-bundle/main.c"), "int main(void){return 0;}\n")
        write(posix.join(root, "tamlinux-tools/src/tam-journal.c"), "int main(void){return 0;}\n")
        write(posix.join(tam, "knowledge/use/journal.html"), "<p>Use <code>tam-journal</code>.</p>\n")
        local code = mod.main({
            "--root", tam,
            "--tamlinux", product,
            "--tamlinux-tools", posix.join(root, "tamlinux-tools"),
            "--quiet",
            "--check",
        })
        T.eq(code, 1)
        write(posix.join(tam, "knowledge/use/demo.html"),
            "<p><code>tam-demo</code> fred.demo <code>tiling.lua</code> <code>tam-hidden-helper</code> <code>tam-bundle</code></p>\n")
        local code2 = mod.main({
            "--root", tam,
            "--tamlinux", product,
            "--tamlinux-tools", posix.join(root, "tamlinux-tools"),
            "--quiet",
            "--check",
        })
        T.eq(code2, 0)
    end)
end)

S.test("mention covers and gap", function()
    with_fixture(function(_, tam, product)
        write(posix.join(tam, "knowledge/use/demo.html"), "<p>Run <code>tam-demo</code> and open fred.demo.</p>\n")
        local report = mod.build_report(tam, product)
        local by_id = {}
        for i = 1, #report.components do by_id[report.components[i].id] = report.components[i] end
        T.eq(by_id["tam-demo"].status, "covered")
        T.contains(by_id["tam-demo"].pages, "use/demo.html")
        T.eq(by_id["fred.demo"].status, "covered")
        T.eq(by_id["tam-hidden-helper"].status, "gap")
        T.eq(by_id["tiling.lua"].status, "gap")
    end)
end)

S.test("exemption marks exempt", function()
    with_fixture(function(_, tam, product)
        write(posix.join(tam, "tools/component-coverage-exemptions.tsv"),
            "tam-hidden-helper\tcommand\tinternal helper\t2026-11-04\n")
        local report = mod.build_report(tam, product)
        local by_id = {}
        for i = 1, #report.components do by_id[report.components[i].id] = report.components[i] end
        T.eq(by_id["tam-hidden-helper"].status, "exempt")
        T.eq(report.counts.exempt, 1)
        T.eq(report.counts.gap, 3) -- tam-demo, fred.demo, tiling.lua
    end)
end)

S.test("check fails on gaps", function()
    with_fixture(function(_, tam, product)
        local code = mod.main({
            "--root", tam,
            "--tamlinux", product,
            "--quiet",
            "--check",
        })
        T.eq(code, 1)
    end)
end)

S.test("json write", function()
    with_fixture(function(_, tam, product)
        local out = posix.join(tam, "knowledge/component-coverage.json")
        local code = mod.main({
            "--root", tam,
            "--tamlinux", product,
            "--quiet",
            "--json", out,
        })
        T.eq(code, 0)
        local data = json.decode(posix.read_file(out))
        T.eq(data.counts.components, 4)
    end)
end)

S.test("missing product skips inventory", function()
    with_fixture(function(_, tam, _)
        local report = mod.build_report(tam, nil)
        T.eq(report.product_root, nil)
        T.eq(report.counts.components, 0)
    end)
end)

if arg and arg[0] and arg[0]:match("test_component_coverage%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
