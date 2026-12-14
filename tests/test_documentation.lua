-- Host capability markup and native identity, independent of installed state.
local script_path = debug.getinfo(1, "S").source:match("^@(.*)$") or (arg and arg[0]) or ""
local script_dir = script_path:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/../tools/lib/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local posix = require("tam.posix")
local proc = require("tam.proc")
local T = require("test")

local ROOT = assert(posix.realpath(script_dir .. "/.."))

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function split_lines(s)
    local out = {}
    if not s or s == "" then return out end
    local pos = 1
    local len = #s
    while pos <= len do
        local nl = s:find("\n", pos, true)
        if not nl then
            local line = s:sub(pos)
            if line:sub(-1) == "\r" then line = line:sub(1, -2) end
            out[#out + 1] = line
            break
        end
        local line = s:sub(pos, nl - 1)
        if line:sub(-1) == "\r" then line = line:sub(1, -2) end
        out[#out + 1] = line
        pos = nl + 1
    end
    return out
end

local function libtam_prefix()
    local home = os.getenv("HOME") or ""
    local local_prefix = home .. "/.local"
    if posix.is_file(local_prefix .. "/lib/libtam.a") then
        return local_prefix
    end
    local found = proc.run({ "pkg-config", "--variable=prefix", "libtam" }, { capture = true })
    if found.code == 0 and trim(found.stdout) ~= "" then
        return trim(found.stdout)
    end
    return local_prefix
end

local LIB = os.getenv("LIBTAM_TEST_PREFIX")
if not LIB or LIB == "" then
    local env_prefix = os.getenv("LIBTAM_PREFIX")
    if env_prefix and env_prefix ~= "" and posix.is_file(env_prefix .. "/lib/libtam.a") then
        LIB = env_prefix
    else
        LIB = libtam_prefix()
    end
end

local IDENTITY_MAIN = [[
#include "version.h"
#include <stdio.h>
#include <stdlib.h>
int main(void) {
    char *label = cultivar_label();
    char *path = cultivar_path("version");
    puts(label ? label : "unavailable");
    puts(path ? path : "unavailable");
    free(label);
    free(path);
}
]]

local S = T.suite("test_documentation")

local function copy_env(base, overrides, removals)
    local env = {}
    for k, v in pairs(base) do env[k] = v end
    if overrides then
        for k, v in pairs(overrides) do env[k] = v end
    end
    if removals then
        for i = 1, #removals do env[removals[i]] = nil end
    end
    return env
end

local function with_doc_env(fn)
    T.with_tempdir(function(root)
        local env = copy_env(posix.environ(), {
            HOME = root,
            XDG_DATA_HOME = root .. "/user",
            TAM_DOC_DIR = root .. "/doc",
            TAM_TLDR_DIR = root .. "/doc/tldr",
            TAM_ARCHWIKI_DIR = root .. "/doc/arch-wiki/html/en",
            INFOPATH = "",
        })

        local function compile(name, sources, main_code, ...)
            local source = root .. "/" .. name .. ".c"
            assert(posix.write_file(source, main_code))
            local binary = root .. "/" .. name
            local argv = {
                "cc", "-D_GNU_SOURCE", "-std=c17",
                "-I" .. ROOT .. "/src",
                "-I" .. LIB .. "/include",
            }
            local flags = { ... }
            for i = 1, #flags do argv[#argv + 1] = flags[i] end
            for i = 1, #sources do argv[#argv + 1] = ROOT .. "/" .. sources[i] end
            argv[#argv + 1] = source
            argv[#argv + 1] = LIB .. "/lib/libtam.a"
            argv[#argv + 1] = "-lz"
            argv[#argv + 1] = "-o"
            argv[#argv + 1] = binary
            proc.run(argv, { capture = true, check = true })
            return binary
        end

        fn(root, env, compile)
    end)
end

S.test("test_all_eight_documentation_combinations_and_no_dead_links", function()
    with_doc_env(function(root, env, compile)
        local binary = compile("markup", { "src/documentation.c", "src/html_scan.c" }, [[
#include "documentation.h"
#include <stdio.h>
#include <stdlib.h>
char *tam_find_tldr_root(const char *unused) {(void)unused; return tam_documentation_root("tldr");}
char *tam_find_archwiki_root(void) {return tam_documentation_root("archwiki");}
int main(void) {
 const char *html="<table><tr><td><a href='info:dir' data-doc-source='info'>Info</a></td><td>Description<span data-doc-missing='info'> MISSING-info</span></td></tr>"
 "<tr><td><a href='tam:tldr' data-doc-source='tldr'>tldr</a></td><td>Description<span data-doc-missing='tldr'> MISSING-tldr</span></td></tr>"
 "<tr><td><a href='tam:archwiki' data-doc-source='archwiki'>Wiki</a></td><td>Description<span data-doc-missing='archwiki'><span> MISSING-archwiki</span></span></td></tr></table>";
 char *out=tam_documentation_markup(html, __builtin_strlen(html));if(!out)return 1;puts(out);free(out);return 0;
}]])
        local files = {
            root .. "/doc/info/bash.info",
            root .. "/doc/tldr/pages/common/tar.md",
            root .. "/doc/arch-wiki/tam/Pacman.html",
        }
        local idents = { "info", "tldr", "archwiki" }
        local hrefs = { "info:dir", "tam:tldr", "tam:archwiki" }
        local bools = { false, true }

        for _, f1 in ipairs(bools) do
            for _, f2 in ipairs(bools) do
                for _, f3 in ipairs(bools) do
                    local flags = { f1, f2, f3 }
                    for i = 1, 3 do
                        assert(posix.makedirs(posix.dirname(files[i])))
                        assert(posix.write_file(files[i], flags[i] and "content" or ""))
                    end
                    local text = proc.run({ binary }, { env = env, capture = true, check = true }).stdout
                    for i = 1, 3 do
                        T.eq(text:find("href='" .. hrefs[i] .. "'", 1, true) ~= nil, flags[i])
                        T.eq(text:find("MISSING-" .. idents[i], 1, true) ~= nil, not flags[i])
                    end
                end
            end
        end

        -- An empty directory or Info directory index alone does not count.
        for i = 1, 3 do assert(posix.unlink(files[i])) end
        assert(posix.write_file(root .. "/doc/info/dir", "index only"))
        local text = proc.run({ binary }, { env = env, capture = true, check = true }).stdout
        T.not_contains(text, "<a ")

        -- Reopening after installing/removing files observes the new state.
        assert(posix.write_file(files[1], "manual"))
        T.contains(proc.run({ binary }, { env = env, capture = true, check = true }).stdout, "href='info:dir'")
        assert(posix.unlink(files[1]))
        T.not_contains(proc.run({ binary }, { env = env, capture = true, check = true }).stdout, "href='info:dir'")
    end)
end)

S.test("test_default_info_directory_and_isolated_override", function()
    with_doc_env(function(root, env, compile)
        local default = root .. "/share/info"
        local binary = compile("info-root", { "src/documentation.c", "src/html_scan.c" }, [[
#include "documentation.h"
#include <stdio.h>
#include <stdlib.h>
char *tam_find_tldr_root(const char *unused) {(void)unused; return NULL;}
char *tam_find_archwiki_root(void) {return NULL;}
int main(void) {
    char *root = tam_documentation_root("info");
    printf("%s\n%d\n", root, tam_documentation_available("info"));
    free(root);
}]], '-DTAM_INFODIR="' .. default .. '"')
        assert(posix.makedirs(default))
        assert(posix.write_file(default .. "/bash.info", "manual"))
        local env_no_doc = copy_env(env, nil, { "TAM_DOC_DIR" })
        T.eq(
            split_lines(proc.run({ binary }, { env = env_no_doc, capture = true, check = true }).stdout),
            { default, "1" }
        )
        T.eq(
            split_lines(proc.run({ binary }, { env = env, capture = true, check = true }).stdout),
            { root .. "/doc/info", "0" }
        )
    end)
end)

S.test("test_archwiki_prefers_tam_and_falls_back_to_html_en", function()
    with_doc_env(function(root, env, compile)
        local binary = compile("awroot", { "src/documentation.c", "src/html_scan.c" }, [[
#include "documentation.h"
#include <stdio.h>
#include <stdlib.h>
char *tam_find_tldr_root(const char *unused) {(void)unused; return tam_documentation_root("tldr");}
char *tam_find_archwiki_root(void) {return tam_documentation_root("archwiki");}
int main(void) {
    char *p = tam_documentation_root("archwiki");
    puts(p ? p : "");
    free(p);
    return 0;
}]])
        local html_dir = root .. "/doc/arch-wiki/html/en"
        local tam_dir = root .. "/doc/arch-wiki/tam"
        assert(posix.makedirs(html_dir))
        T.eq(trim(proc.run({ binary }, { env = env, capture = true, check = true }).stdout), html_dir)
        assert(posix.makedirs(tam_dir))
        T.eq(trim(proc.run({ binary }, { env = env, capture = true, check = true }).stdout), tam_dir)

        -- When TAM_DOC_DIR is unset, prefer $XDG_DATA_HOME/doc/arch-wiki/tam
        -- and ~/.local/share/doc/arch-wiki/tam ahead of TAM_DOCDIR.
        local user_xdg_tam = root .. "/user/doc/arch-wiki/tam"
        assert(posix.makedirs(user_xdg_tam))
        local env_no_doc = copy_env(env, nil, { "TAM_DOC_DIR" })
        T.eq(trim(proc.run({ binary }, { env = env_no_doc, capture = true, check = true }).stdout), user_xdg_tam)

        local home_tam = root .. "/.local/share/doc/arch-wiki/tam"
        assert(posix.makedirs(home_tam))
        local env_no_xdg = copy_env(env_no_doc, nil, { "XDG_DATA_HOME" })
        T.eq(trim(proc.run({ binary }, { env = env_no_xdg, capture = true, check = true }).stdout), home_tam)
    end)
end)

S.test("test_native_identity_uses_version_and_never_stale_fallback", function()
    with_doc_env(function(root, env, compile)
        local native = root .. "/native"
        assert(posix.makedirs(native))
        assert(posix.write_file(native .. "/VERSION", "0.6.37\n"))
        local cultivar = native .. "/share/tamlinux/cultivar"
        assert(posix.makedirs(posix.dirname(cultivar)))
        assert(posix.write_file(cultivar, "KBN WB\n"))
        local binary = compile("identity", { "src/identity.c" }, IDENTITY_MAIN,
            '-DTAM_CULTIVAR_ROOT="' .. native .. '"')
        local test_env = copy_env(env, {
            TAMLINUX_VERSION = "0.6.24",
            XDG_CONFIG_HOME = root .. "/config",
        })
        local stale = root .. "/config/tamlinux"
        assert(posix.makedirs(stale))
        assert(posix.write_file(stale .. "/version", "0.6.24\n"))
        local text = proc.run({ binary }, { env = test_env, capture = true, check = true }).stdout
        T.eq(split_lines(text), { "KBN WB 0.6.37", native .. "/VERSION" })
        local bad_values = { "", "bad version\n", "../escape\n" }
        for i = 1, #bad_values do
            assert(posix.write_file(native .. "/VERSION", bad_values[i]))
            local lines = split_lines(proc.run({ binary }, { env = test_env, capture = true, check = true }).stdout)
            T.eq(lines[1], "unavailable")
        end
    end)
end)

S.test("test_development_command_follows_active_cultivar", function()
    with_doc_env(function(root, env, compile)
        local active = root .. "/current"
        local native = root .. "/versions/tamlinux-0.6.37"
        local cultivar = native .. "/share/tamlinux/cultivar"
        assert(posix.makedirs(posix.dirname(cultivar)))
        assert(posix.write_file(cultivar, "KBN WB\n"))
        local version_file = native .. "/VERSION"
        assert(posix.write_file(version_file, "0.6.37\n"))
        assert(posix.symlink(native, active))
        local binary = compile("development", { "src/identity.c" }, IDENTITY_MAIN,
            '-DTAM_ACTIVE_CULTIVAR_ROOT="' .. active .. '"')

        local config = root .. "/config/tamlinux"
        assert(posix.makedirs(config))
        assert(posix.write_file(config .. "/version", "0.6.37\n"))
        assert(posix.write_file(config .. "/cultivar", "Fallback\n"))
        local test_env = copy_env(env, {
            XDG_CONFIG_HOME = posix.dirname(config),
            TAMLINUX_VERSION = "0.6.36",
        }, { "PKEXEC_UID" })

        local function identity()
            return split_lines(proc.run({ binary }, { env = test_env, capture = true, check = true }).stdout)
        end

        T.eq(identity(), { "KBN WB 0.6.37", active .. "/VERSION" })
        assert(posix.unlink(cultivar))
        T.eq(identity(), { "0.6.37", active .. "/VERSION" })
        assert(posix.write_file(version_file, "bad version\n"))
        T.eq(identity(), { "Fallback 0.6.37", config .. "/version" })
        assert(posix.unlink(active))
        T.eq(identity(), { "Fallback 0.6.37", config .. "/version" })
    end)
end)

if arg and arg[0] and arg[0]:match("test_documentation%.lua$") then
    os.exit(S.run() and 0 or 1)
end

return S
