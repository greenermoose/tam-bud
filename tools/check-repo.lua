#!/usr/bin/env lua5.5
-- check-repo.lua: Deterministic drift checks across copied repository facts.
--
-- Usage: check-repo.lua [--root DIR]
--
-- Checks the copied-fact invariants defined in docs/plans/dev-loop.md (TCK12, TCK13):
--   1. Command version (src/version.h -> tests/run.lua|tests/run.sh, ROADMAP.md, development.md)
--   2. Corpus version (knowledge/version -> ROADMAP.md)
--   3. Build inputs (src/*.c and src/*.h -> Makefile SRC and DEPS)
--   4. Plan index (docs/plans/**/*.md -> docs/plans/README)
--   5. Repository map (top-level entries and docs/ and work/ subdirectories -> docs/repo-map.md)
--   6. Relative links (tracked Markdown and README files -> existing target paths)
--   7. Lane table (AGENTS.md lane table -> existing paths)
--   8. Pager fixtures (tests/run.lua|tests/run.sh interactive tests -> tests/fixtures/, not knowledge/)
--   9. No Python (no tracked *.py files or python shebangs outside prose/docs directories)
--
-- Prints one finding per line naming the file, line, expected value and fix.
-- Exits 0 when clean, 1 when drift is found.

local function script_dir()
    local src = debug.getinfo(1, "S").source
    local p = src and src:match("^@(.*)$")
    if p then
        return p:match("^(.*)/[^/]+$") or "."
    end
    if arg and arg[0] then
        return arg[0]:match("^(.*)/[^/]+$") or "."
    end
    return "."
end

local DIR = script_dir()
local LIB_PATH = DIR .. "/lib/?.lua"
local TAM_PATHS = DIR .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua"
if not package.path:find(LIB_PATH, 1, true) then
    package.path = LIB_PATH .. ";" .. TAM_PATHS .. ";" .. package.path
end
local HOME = os.getenv("HOME")
if HOME and HOME ~= "" then
    local user_cpath = HOME .. "/.local/lib/lua/5.5/?.so"
    if not package.cpath:find(user_cpath, 1, true) then
        package.cpath = user_cpath .. ";" .. package.cpath
    end
end

local posix = require("tam.posix")
local re = require("tam.re")
local proc = require("tam.proc")
local cli = require("tam.cli")

local M = {}

local CATEGORIES = {
    "you edit",
    "script edits",
    "generated, never edit",
    "history, read-only",
}
M.CATEGORIES = CATEGORIES

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function rtrim(s)
    return (s:gsub("%s+$", ""))
end

local function split_lines(text)
    local out = {}
    local pos = 1
    local len = #text
    while pos <= len do
        local nl = text:find("\n", pos, true)
        if not nl then
            local line = text:sub(pos)
            if line:sub(-1) == "\r" then line = line:sub(1, -2) end
            out[#out + 1] = line
            break
        end
        local line = text:sub(pos, nl - 1)
        if line:sub(-1) == "\r" then line = line:sub(1, -2) end
        out[#out + 1] = line
        pos = nl + 1
    end
    return out
end

function M.format_finding(rel_file, line, check, problem, expected, fix)
    return string.format("%s:%d: %s: %s; expected %s; fix: %s",
        rel_file, line, check, problem, expected, fix)
end

function M.read_lines(root, rel_path)
    local path = posix.join(root, rel_path)
    if not posix.is_file(path) then
        return nil
    end
    local data = posix.read_file(path)
    if not data then return nil end
    return split_lines(data)
end

local HEADER_CMD_RE = re.compile([[\*\*Current Command Version:\*\*\s*`([^`]+)`]])
local HEADER_CORPUS_RE = re.compile([[\*\*Current Corpus Version:\*\*\s*`([^`]+)`]])
local DEV_ROW_RE = re.compile([[^\s*\|\s*`dev`\s*\|\s*([^|/]+?)\s*/\s*([^|]+?)\s*\|]])
local TABLE_ROW_RE = re.compile([[^\|\s*\*\*([^*]+)\*\*\s*\|]])

function M.parse_roadmap_sections(lines)
    -- Locate header versions, section 2 delivered-history rows, and section 3 dev row.
    local cmd_header = nil
    local corpus_header = nil
    local dev_row = nil
    local history_rows = {}
    local in_section_2 = false
    local section_2_last_line = 1

    for idx = 1, #lines do
        local line = lines[idx]
        local m_cmd = HEADER_CMD_RE:search(line)
        if m_cmd and cmd_header == nil then
            cmd_header = { idx, trim(m_cmd:group(1)) }
        end
        local m_cor = HEADER_CORPUS_RE:search(line)
        if m_cor and corpus_header == nil then
            corpus_header = { idx, trim(m_cor:group(1)) }
        end

        if line:sub(1, 23) == "## 2. Delivered history"
            or line:sub(1, 23) == "## 3. Delivered history"
            or line:sub(1, 24) == "## Phases and milestones" then
            in_section_2 = true
            section_2_last_line = idx
        else
            if in_section_2 and line:sub(1, 3) == "## " then
                in_section_2 = false
            end
            if in_section_2 then
                if trim(line):sub(1, 1) == "|" then
                    section_2_last_line = idx
                end
                local m_row = TABLE_ROW_RE:match(line)
                if m_row then
                    history_rows[#history_rows + 1] = { idx, trim(m_row:group(1)) }
                end
            end
            local m_dev = DEV_ROW_RE:match(line)
            if m_dev and dev_row == nil then
                dev_row = { idx, trim(m_dev:group(1)), trim(m_dev:group(2)) }
            end
        end
    end

    return {
        cmd_header = cmd_header,
        corpus_header = corpus_header,
        dev_row = dev_row,
        history_rows = history_rows,
        section_2_last_line = section_2_last_line,
    }
end

-- ---------------------------------------------------------------------------
-- 1. Command version
-- ---------------------------------------------------------------------------

local CMD_VER_RE = re.compile([[^#define\s+TAM_COMMAND_VERSION\s+"([^"]+)"]])
-- Matches both shell regex `^tam command 0.32.0` and Lua pattern `^tam command 0%.32%.0`
local RUN_VER_RE = re.compile([[\^tam command ([0-9]+)%?\.([0-9]+)%?\.([0-9]+)]])

local function resolve_test_runner(root)
    if posix.is_file(posix.join(root, "tests/run.lua")) then
        return "tests/run.lua"
    end
    if posix.is_file(posix.join(root, "tests/run.sh")) then
        return "tests/run.sh"
    end
    return nil
end

function M.check_command_version(root)
    local findings = {}
    local ver_lines = M.read_lines(root, "src/version.h")
    if ver_lines == nil then
        return {
            M.format_finding(
                "src/version.h", 1, "Command version",
                "missing src/version.h",
                '\'#define TAM_COMMAND_VERSION "X.Y.Z"\'',
                "restore src/version.h"
            ),
        }
    end

    local cmd_ver = nil
    for idx = 1, #ver_lines do
        local m = CMD_VER_RE:match(ver_lines[idx])
        if m then
            cmd_ver = trim(m:group(1))
            break
        end
    end

    if not cmd_ver or cmd_ver == "" then
        return {
            M.format_finding(
                "src/version.h", 1, "Command version",
                "TAM_COMMAND_VERSION macro not found",
                '\'#define TAM_COMMAND_VERSION "X.Y.Z"\'',
                "define TAM_COMMAND_VERSION in src/version.h"
            ),
        }
    end

    -- The top-level VERSION file repeats the command version.
    local file_lines = M.read_lines(root, "VERSION")
    local file_ver = file_lines and file_lines[1] and trim(file_lines[1])
    if file_ver ~= cmd_ver then
        findings[#findings + 1] = M.format_finding(
            "VERSION", 1, "Command version",
            file_ver and string.format("VERSION says '%s'", file_ver) or "missing VERSION",
            string.format("'%s' (from src/version.h)", cmd_ver),
            string.format("write %s to VERSION", cmd_ver)
        )
    end

    -- Copy 1: tests/run.lua (falling back to tests/run.sh) assertion
    local run_rel = resolve_test_runner(root)
    if run_rel == nil then
        findings[#findings + 1] = M.format_finding(
            "tests/run.lua", 1, "Command version",
            "missing tests/run.lua (or tests/run.sh)",
            string.format("'^tam command %s' assertion (from src/version.h)", cmd_ver),
            "restore tests/run.lua"
        )
    else
        local run_lines = M.read_lines(root, run_rel)
        local found_assert = false
        for idx = 1, #run_lines do
            local m = RUN_VER_RE:search(run_lines[idx])
            if m then
                found_assert = true
                local actual = m:group(1) .. "." .. m:group(2) .. "." .. m:group(3)
                if actual ~= cmd_ver then
                    findings[#findings + 1] = M.format_finding(
                        run_rel, idx, "Command version",
                        string.format("--version assertion has '%s'", actual),
                        string.format("'^tam command %s' (from src/version.h)", cmd_ver),
                        string.format("update %s line %d to '^tam command %s'", run_rel, idx, cmd_ver)
                    )
                end
            end
        end
        if not found_assert then
            findings[#findings + 1] = M.format_finding(
                run_rel, 1, "Command version",
                "missing '--version' command assertion",
                string.format("'^tam command %s' (from src/version.h)", cmd_ver),
                string.format("add '^tam command %s' assertion in %s", cmd_ver, run_rel)
            )
        end
    end

    -- Copies 2, 3, 4: ROADMAP.md header, dev row, and delivered-history row
    local rm_lines = M.read_lines(root, "ROADMAP.md")
    if rm_lines == nil then
        findings[#findings + 1] = M.format_finding(
            "ROADMAP.md", 1, "Command version",
            "missing ROADMAP.md",
            string.format("command version '%s' (from src/version.h)", cmd_ver),
            "restore ROADMAP.md"
        )
    else
        local rm = M.parse_roadmap_sections(rm_lines)
        if rm.cmd_header == nil then
            findings[#findings + 1] = M.format_finding(
                "ROADMAP.md", 1, "Command version",
                "missing Current Command Version header",
                string.format("'**Current Command Version:** `%s`.' (from src/version.h)", cmd_ver),
                string.format("set '**Current Command Version:** `%s`.' in ROADMAP.md", cmd_ver)
            )
        elseif rm.cmd_header[2] ~= cmd_ver then
            local line_no, actual = rm.cmd_header[1], rm.cmd_header[2]
            findings[#findings + 1] = M.format_finding(
                "ROADMAP.md", line_no, "Command version",
                string.format("Current Command Version header has '%s'", actual),
                string.format("'%s' (from src/version.h)", cmd_ver),
                string.format("update ROADMAP.md line %d to '**Current Command Version:** `%s`.'", line_no, cmd_ver)
            )
        end

        if rm.dev_row == nil then
            findings[#findings + 1] = M.format_finding(
                "ROADMAP.md", 1, "Command version",
                "missing `dev` row in section 3",
                string.format("'| `dev` | %s / <corpus> |' (from src/version.h)", cmd_ver),
                string.format("add the `dev` row with command version %s in section 3 of ROADMAP.md", cmd_ver)
            )
        elseif rm.dev_row[2] ~= cmd_ver then
            local line_no, actual_cmd, actual_cor = rm.dev_row[1], rm.dev_row[2], rm.dev_row[3]
            findings[#findings + 1] = M.format_finding(
                "ROADMAP.md", line_no, "Command version",
                string.format("`dev` row has command version '%s'", actual_cmd),
                string.format("'%s / %s' (from src/version.h)", cmd_ver, actual_cor),
                string.format("update ROADMAP.md line %d to '| `dev` | %s / %s |'", line_no, cmd_ver, actual_cor)
            )
        end

        local esc_cmd = re.escape(cmd_ver)
        local cmd_hist_re = re.compile([[(?:^|\b)]] .. esc_cmd .. [[(?:\s+command\b|$)]])
        local corpus_same_re = re.compile(esc_cmd .. [[\s+corpus\b]])
        local has_cmd_history = false
        for i = 1, #rm.history_rows do
            local cell = rm.history_rows[i][2]
            if cmd_hist_re:search(cell) and not corpus_same_re:search(cell) then
                has_cmd_history = true
                break
            end
        end
        if not has_cmd_history then
            findings[#findings + 1] = M.format_finding(
                "ROADMAP.md", rm.section_2_last_line, "Command version",
                string.format("delivered-history table has no row naming command version '%s'", cmd_ver),
                string.format("a delivered-history row naming '**%s command**' (from src/version.h)", cmd_ver),
                string.format("add a '| **%s command** | ... |' row to section 2 of ROADMAP.md", cmd_ver)
            )
        end
    end

    -- Copy 5: docs/plans/development.md decision-record entry
    local dev_lines = M.read_lines(root, "docs/plans/development.md")
    if dev_lines == nil then
        findings[#findings + 1] = M.format_finding(
            "docs/plans/development.md", 1, "Command version",
            "missing docs/plans/development.md",
            string.format("decision-record entry naming 'Command %s' (from src/version.h)", cmd_ver),
            "restore docs/plans/development.md"
        )
    else
        local in_decisions = false
        local decision_line = 1
        local found_decision = false
        local dec_re = re.compile([[\b(?:Command|tam)\s+]] .. re.escape(cmd_ver) .. [[\b]])
        for idx = 1, #dev_lines do
            local line = dev_lines[idx]
            if line:sub(1, 18) == "## Decision record" then
                in_decisions = true
                decision_line = idx
            else
                if in_decisions and line:sub(1, 3) == "## " then
                    in_decisions = false
                end
                if in_decisions and dec_re:search(line) then
                    found_decision = true
                    break
                end
            end
        end
        if not found_decision then
            findings[#findings + 1] = M.format_finding(
                "docs/plans/development.md", decision_line, "Command version",
                string.format("decision record has no entry naming command version '%s'", cmd_ver),
                string.format("'- **YYYY-MM-DD:** Command %s (patch|minor): <summary>' (from src/version.h)", cmd_ver),
                string.format("add a decision-record entry for Command %s under '## Decision record' in docs/plans/development.md", cmd_ver)
            )
        end
    end

    return findings
end

-- ---------------------------------------------------------------------------
-- 2. Corpus version
-- ---------------------------------------------------------------------------

function M.check_corpus_version(root)
    local findings = {}
    local ver_lines = M.read_lines(root, "knowledge/version")
    if not ver_lines or #ver_lines == 0 or trim(ver_lines[1]) == "" then
        return {
            M.format_finding(
                "knowledge/version", 1, "Corpus version",
                "missing or empty knowledge/version",
                "corpus version 'X.Y.Z'",
                "write the current corpus version to knowledge/version"
            ),
        }
    end
    local corpus_ver = trim(ver_lines[1])

    local rm_lines = M.read_lines(root, "ROADMAP.md")
    if rm_lines == nil then
        return {
            M.format_finding(
                "ROADMAP.md", 1, "Corpus version",
                "missing ROADMAP.md",
                string.format("corpus version '%s' (from knowledge/version)", corpus_ver),
                "restore ROADMAP.md"
            ),
        }
    end

    local rm = M.parse_roadmap_sections(rm_lines)
    if rm.corpus_header == nil then
        findings[#findings + 1] = M.format_finding(
            "ROADMAP.md", 1, "Corpus version",
            "missing Current Corpus Version header",
            string.format("'**Current Corpus Version:** `%s`.' (from knowledge/version)", corpus_ver),
            string.format("set '**Current Corpus Version:** `%s`.' in ROADMAP.md", corpus_ver)
        )
    elseif rm.corpus_header[2] ~= corpus_ver then
        local line_no, actual = rm.corpus_header[1], rm.corpus_header[2]
        findings[#findings + 1] = M.format_finding(
            "ROADMAP.md", line_no, "Corpus version",
            string.format("Current Corpus Version header has '%s'", actual),
            string.format("'%s' (from knowledge/version)", corpus_ver),
            string.format("update ROADMAP.md line %d to '**Current Corpus Version:** `%s`.'", line_no, corpus_ver)
        )
    end

    if rm.dev_row == nil then
        findings[#findings + 1] = M.format_finding(
            "ROADMAP.md", 1, "Corpus version",
            "missing `dev` row in section 3",
            string.format("'| `dev` | <command> / %s |' (from knowledge/version)", corpus_ver),
            string.format("add the `dev` row with corpus version %s in section 3 of ROADMAP.md", corpus_ver)
        )
    elseif rm.dev_row[3] ~= corpus_ver then
        local line_no, actual_cmd, actual_cor = rm.dev_row[1], rm.dev_row[2], rm.dev_row[3]
        findings[#findings + 1] = M.format_finding(
            "ROADMAP.md", line_no, "Corpus version",
            string.format("`dev` row has corpus version '%s'", actual_cor),
            string.format("'%s / %s' (from knowledge/version)", actual_cmd, corpus_ver),
            string.format("update ROADMAP.md line %d to '| `dev` | %s / %s |'", line_no, actual_cmd, corpus_ver)
        )
    end

    local corpus_hist_re = re.compile([[\b]] .. re.escape(corpus_ver) .. [[\s+corpus\b]])
    local has_corpus_history = false
    for i = 1, #rm.history_rows do
        local cell = rm.history_rows[i][2]
        if corpus_hist_re:search(cell) or cell == corpus_ver then
            has_corpus_history = true
            break
        end
    end
    if not has_corpus_history then
        findings[#findings + 1] = M.format_finding(
            "ROADMAP.md", rm.section_2_last_line, "Corpus version",
            string.format("delivered-history table has no row naming corpus version '%s'", corpus_ver),
            string.format("a delivered-history row naming '**%s corpus**' (from knowledge/version)", corpus_ver),
            string.format("add a '| **%s corpus** | ... |' row to section 2 of ROADMAP.md", corpus_ver)
        )
    end

    return findings
end

-- ---------------------------------------------------------------------------
-- 3. Build inputs
-- ---------------------------------------------------------------------------

function M.parse_makefile_var(lines, var_name)
    -- Return (line_no, list_of_tokens) for `var_name := ...` (supporting backslash continuations).
    local pattern = re.compile("^" .. re.escape(var_name) .. [[\s*:?=\s*(.*)$]])
    for idx = 1, #lines do
        local m = pattern:match(lines[idx])
        if m then
            local chunks = { m:group(1) }
            local cur = idx
            while rtrim(chunks[#chunks]):sub(-1) == "\\" and cur < #lines do
                local trimmed = rtrim(chunks[#chunks])
                chunks[#chunks] = trimmed:sub(1, -2)
                cur = cur + 1
                chunks[#chunks + 1] = lines[cur]
            end
            local tokens = {}
            for tok in table.concat(chunks, " "):gmatch("%S+") do
                tokens[#tokens + 1] = tok
            end
            return idx, tokens
        end
    end
    return nil, {}
end

local INCLUDE_OBJS_RE = re.compile([[^-include\s+\$\(OBJS:\.o=\.d\)]])

function M.check_build_inputs(root)
    local findings = {}
    local mk_lines = M.read_lines(root, "Makefile")
    if mk_lines == nil then
        return {
            M.format_finding(
                "Makefile", 1, "Build inputs",
                "missing Makefile",
                "SRC and DEPS matching src/*.c and src/*.h",
                "restore Makefile"
            ),
        }
    end

    local src_dir = posix.join(root, "src")
    local disk_c, disk_h = {}, {}
    if posix.is_dir(src_dir) then
        local walked = posix.walk_files(src_dir)
        for i = 1, #walked do
            local rel = "src/" .. walked[i].rel
            if rel:sub(-2) == ".c" then
                disk_c[#disk_c + 1] = rel
            elseif rel:sub(-2) == ".h" then
                disk_h[#disk_h + 1] = rel
            end
        end
        table.sort(disk_c)
        table.sort(disk_h)
    end

    local has_mmd_mp = false
    local has_include_d = false
    for i = 1, #mk_lines do
        local line = mk_lines[i]
        if line:find("-MMD", 1, true) and line:find("-MP", 1, true) then
            has_mmd_mp = true
        end
        if INCLUDE_OBJS_RE:match(line) then
            has_include_d = true
        end
    end
    local generated_headers = has_mmd_mp and has_include_d

    local checks = {
        { "SRC", disk_c, "src/*.c" },
        { "DEPS", disk_h, "src/*.h" },
    }
local function expand_makefile_var(lines, var_name, seen)
    local line_no, tokens = M.parse_makefile_var(lines, var_name)
    if line_no == nil then return nil, {} end
    seen = seen or {}
    if seen[var_name] then return line_no, {} end
    seen[var_name] = true
    local raw = table.concat(tokens, " ")
    -- Unwrap $(sort ...) with balanced parentheses before tokenizing.
    while true do
        local s, e = raw:find("$(sort ", 1, true)
        if not s then break end
        local depth, pos = 1, e + 1
        while pos <= #raw and depth > 0 do
            local ch = raw:sub(pos, pos)
            if ch == "(" then depth = depth + 1
            elseif ch == ")" then depth = depth - 1 end
            pos = pos + 1
        end
        if depth ~= 0 then break end
        raw = raw:sub(1, s - 1) .. raw:sub(e + 1, pos - 2) .. raw:sub(pos)
    end
    local out, out_set = {}, {}
    for tok in raw:gmatch("%S+") do
        local ref = tok:match("^%$%(([A-Za-z0-9_]+)%)$")
        if ref then
            local _, sub = expand_makefile_var(lines, ref, seen)
            for i = 1, #sub do
                if not out_set[sub[i]] then
                    out_set[sub[i]] = true
                    out[#out + 1] = sub[i]
                end
            end
        elseif not out_set[tok] then
            out_set[tok] = true
            out[#out + 1] = tok
        end
    end
    seen[var_name] = nil
    return line_no, out
end

    for ci = 1, #checks do
        local var_name, disk_files, glob_desc = checks[ci][1], checks[ci][2], checks[ci][3]
        if not (var_name == "DEPS" and generated_headers) then
            local line_no, listed = expand_makefile_var(mk_lines, var_name)
            if line_no == nil then
                findings[#findings + 1] = M.format_finding(
                    "Makefile", 1, "Build inputs",
                    string.format("%s definition not found", var_name),
                    string.format("%s listing all %s files (%s)", var_name, glob_desc, table.concat(disk_files, " ")),
                    string.format("define %s in Makefile", var_name)
                )
            else
                local listed_set, disk_set = {}, {}
                for i = 1, #listed do listed_set[listed[i]] = true end
                for i = 1, #disk_files do disk_set[disk_files[i]] = true end

                local missing_list = {}
                for f in pairs(disk_set) do
                    if not listed_set[f] then missing_list[#missing_list + 1] = f end
                end
                table.sort(missing_list)
                for i = 1, #missing_list do
                    local missing = missing_list[i]
                    findings[#findings + 1] = M.format_finding(
                        "Makefile", line_no, "Build inputs",
                        string.format("%s is missing '%s' (present on disk in src/)", var_name, missing),
                        string.format("'%s' in %s", missing, var_name),
                        string.format("add '%s' to %s on Makefile line %d", missing, var_name, line_no)
                    )
                end

                local extra_list = {}
                for f in pairs(listed_set) do
                    if not disk_set[f] then extra_list[#extra_list + 1] = f end
                end
                table.sort(extra_list)
                for i = 1, #extra_list do
                    local extra = extra_list[i]
                    findings[#findings + 1] = M.format_finding(
                        "Makefile", line_no, "Build inputs",
                        string.format("%s lists missing file '%s' (not found in src/)", var_name, extra),
                        string.format("only existing %s files in %s", glob_desc, var_name),
                        string.format("remove '%s' from %s on Makefile line %d or create %s", extra, var_name, line_no, extra)
                    )
                end
            end
        end
    end

    return findings
end

-- ---------------------------------------------------------------------------
-- 4. Plan index
-- ---------------------------------------------------------------------------

local PLAN_ROW_LINK_RE = re.compile([[^Plan: .+ <([^<>]+)>$]])

function M.check_plan_index(root)
    local findings = {}
    local plans_dir = posix.join(root, "docs", "plans")
    local readme_rel = "docs/plans/README"
    local readme_lines = M.read_lines(root, readme_rel)
    if readme_lines == nil then
        return {
            M.format_finding(
                readme_rel, 1, "Plan index",
                "missing docs/plans/README",
                "one Plan entry per Markdown file under docs/plans/",
                "restore docs/plans/README"
            ),
        }
    end

    local disk_plans = {}
    if posix.is_dir(plans_dir) then
        local walked = posix.walk_files(plans_dir)
        for i = 1, #walked do
            if walked[i].rel:sub(-3) == ".md" then
                disk_plans[walked[i].rel] = true
            end
        end
    end

    local rows_by_target = {}
    for idx = 1, #readme_lines do
        local m = PLAN_ROW_LINK_RE:match(readme_lines[idx])
        if m then
            local raw_target = trim(m:group(1))
            local hash = raw_target:find("#", 1, true)
            local target = trim(hash and raw_target:sub(1, hash - 1) or raw_target)
            if target ~= "" and not target:find("://", 1, true) then
                local norm = posix.normpath(target)
                if not rows_by_target[norm] then rows_by_target[norm] = {} end
                local list = rows_by_target[norm]
                list[#list + 1] = idx
            end
        end
    end

    local target_keys = {}
    for k in pairs(rows_by_target) do target_keys[#target_keys + 1] = k end
    table.sort(target_keys)
    for i = 1, #target_keys do
        local target = target_keys[i]
        local line_nums = rows_by_target[target]
        if not disk_plans[target] then
            findings[#findings + 1] = M.format_finding(
                readme_rel, line_nums[1], "Plan index",
                string.format("Plan entry links to missing file 'docs/plans/%s'", target),
                "only existing Markdown files under docs/plans/",
                string.format("remove the entry for '%s' on %s:%d or create docs/plans/%s",
                    target, readme_rel, line_nums[1], target)
            )
        end
        if #line_nums > 1 then
            for j = 2, #line_nums do
                local dup_line = line_nums[j]
                findings[#findings + 1] = M.format_finding(
                    readme_rel, dup_line, "Plan index",
                    string.format("duplicate Plan entry for 'docs/plans/%s' (first on line %d)", target, line_nums[1]),
                    string.format("exactly one entry for '%s' in %s", target, readme_rel),
                    string.format("remove the duplicate entry on %s:%d", readme_rel, dup_line)
                )
            end
        end
    end

    local last_line = #readme_lines > 0 and #readme_lines or 1
    local plan_list = {}
    for k in pairs(disk_plans) do plan_list[#plan_list + 1] = k end
    table.sort(plan_list)
    for i = 1, #plan_list do
        local plan_rel = plan_list[i]
        if not rows_by_target[plan_rel] then
            findings[#findings + 1] = M.format_finding(
                readme_rel, last_line, "Plan index",
                string.format("missing Plan entry for 'docs/plans/%s'", plan_rel),
                string.format("exactly one 'Plan: Title <%s>' entry in %s", plan_rel, readme_rel),
                string.format("add a Plan entry for '%s' to %s", plan_rel, readme_rel)
            )
        end
    end

    return findings
end

-- ---------------------------------------------------------------------------
-- 5. Repository map
-- ---------------------------------------------------------------------------

local BUILD_VAR_RE = re.compile([[^BUILD\s*:?=\s*build\b]], re.M)

function M.expected_repo_map_entries(root)
    -- Return table mapping normalized entry key -> display name for top-level and docs/ & work/ subdirs.
    local entries = {}
    local top_names = posix.listdir(root) or {}
    for i = 1, #top_names do
        local name = top_names[i]
        if name:sub(1, 1) ~= "." and name ~= "__pycache__" then
            local full = posix.join(root, name)
            entries[name] = posix.is_dir(full) and (name .. "/") or name
        end
    end

    -- build/ is generated by `make command` and may be absent right after `make clean`
    if not entries["build"] then
        local gi = posix.join(root, ".gitignore")
        local mk = posix.join(root, "Makefile")
        local has_build = false
        if posix.is_file(gi) then
            local data = posix.read_file(gi) or ""
            if data:find("build", 1, true) then has_build = true end
        end
        if not has_build and posix.is_file(mk) then
            local data = posix.read_file(mk) or ""
            if BUILD_VAR_RE:search(data) then has_build = true end
        end
        if has_build then
            entries["build"] = "build/"
        end
    end

    for _, top in ipairs({ "docs", "work" }) do
        local folder = posix.join(root, top)
        if posix.is_dir(folder) then
            local sub_names = posix.listdir(folder) or {}
            for i = 1, #sub_names do
                local name = sub_names[i]
                if name:sub(1, 1) ~= "." and name ~= "__pycache__" then
                    local full = posix.join(folder, name)
                    if posix.is_dir(full) then
                        local key = top .. "/" .. name
                        entries[key] = key .. "/"
                    end
                end
            end
        end
    end

    return entries
end

local ENTRY_BULLET_RE = re.compile([[^\s*[-*]\s+`([^`]+)`]])
local BACKTICK_RE = re.compile([[`([^`]+)`]])

function M.check_repo_map(root)
    local findings = {}
    local map_rel = "docs/repo-map.md"
    local map_lines = M.read_lines(root, map_rel)
    if map_lines == nil then
        return {
            M.format_finding(
                map_rel, 1, "Repository map",
                "missing docs/repo-map.md",
                "one line per top-level entry and docs/ and work/ subdirectory",
                "create docs/repo-map.md"
            ),
        }
    end

    local expected = M.expected_repo_map_entries(root)
    local seen = {}

    for idx = 1, #map_lines do
        local line = map_lines[idx]
        local code_matches = BACKTICK_RE:findall(line)
        local lower = line:lower()
        local found_cat = nil
        for i = 1, #CATEGORIES do
            if lower:find(CATEGORIES[i], 1, true) then
                found_cat = CATEGORIES[i]
                break
            end
        end

        local m_bullet = ENTRY_BULLET_RE:match(line)
        if m_bullet or (#code_matches > 0 and found_cat ~= nil) then
            local raw_entry = trim(m_bullet and m_bullet:group(1) or code_matches[1])
            local key = raw_entry:gsub("/+$", "")
            if not seen[key] then seen[key] = {} end
            local list = seen[key]
            list[#list + 1] = { idx, raw_entry, found_cat }
        end
    end

    local cat_reprs = {}
    for i = 1, #CATEGORIES do cat_reprs[i] = "'" .. CATEGORIES[i] .. "'" end
    local cat_list_str = table.concat(cat_reprs, ", ")

    local seen_keys = {}
    for k in pairs(seen) do seen_keys[#seen_keys + 1] = k end
    table.sort(seen_keys)
    for i = 1, #seen_keys do
        local key = seen_keys[i]
        local occurrences = seen[key]
        local first_line, raw_entry, found_cat = occurrences[1][1], occurrences[1][2], occurrences[1][3]
        if found_cat == nil then
            findings[#findings + 1] = M.format_finding(
                map_rel, first_line, "Repository map",
                string.format("entry '%s' has no valid category", raw_entry),
                "one of " .. cat_list_str,
                string.format("mark '%s' with a valid category on %s:%d", raw_entry, map_rel, first_line)
            )
        end
        if not expected[key] then
            findings[#findings + 1] = M.format_finding(
                map_rel, first_line, "Repository map",
                string.format("line for missing entry '%s'", raw_entry),
                "only existing top-level entries and docs/ and work/ subdirectories",
                string.format("remove '%s' on %s:%d or create %s", raw_entry, map_rel, first_line, raw_entry)
            )
        end
        if #occurrences > 1 then
            for j = 2, #occurrences do
                local dup_line, dup_raw = occurrences[j][1], occurrences[j][2]
                findings[#findings + 1] = M.format_finding(
                    map_rel, dup_line, "Repository map",
                    string.format("duplicate line for '%s' (first on line %d)", dup_raw, first_line),
                    string.format("exactly one line for '%s' in %s", dup_raw, map_rel),
                    string.format("remove the duplicate '%s' line on %s:%d", dup_raw, map_rel, dup_line)
                )
            end
        end
    end

    local last_line = #map_lines > 0 and #map_lines or 1
    local exp_keys = {}
    for k in pairs(expected) do exp_keys[#exp_keys + 1] = k end
    table.sort(exp_keys)
    for i = 1, #exp_keys do
        local key = exp_keys[i]
        if not seen[key] then
            local display = expected[key]
            findings[#findings + 1] = M.format_finding(
                map_rel, last_line, "Repository map",
                string.format("missing line for '%s'", display),
                string.format("one line describing '%s' in %s", display, map_rel),
                string.format("add a '- `%s` \xe2\x80\x94 *<category>*. ...' line to %s", display, map_rel)
            )
        end
    end

    return findings
end

-- ---------------------------------------------------------------------------
-- 6. Relative links
-- ---------------------------------------------------------------------------

function M.list_tracked_markdown(root)
    local res = proc.run(
        { "git", "-C", root, "ls-files", "*.md", "README", "**/README" },
        { capture = true }
    )
    if res.code == 0 and trim(res.stdout) ~= "" then
        local out = split_lines(res.stdout)
        table.sort(out)
        return out
    end
    local out = {}
    local walked = posix.walk_files(root)
    for i = 1, #walked do
        local rel = walked[i].rel
        if not (rel == ".git" or rel:sub(1, 5) == ".git/" or rel:find("/.git/", 1, true)) then
            local base = posix.basename(rel)
            if rel:sub(-3) == ".md" or base == "README" then
                out[#out + 1] = rel
            end
        end
    end
    table.sort(out)
    return out
end

local MD_TOKEN_RE = re.compile([=[(!?\[(?:`[^`]*`|[^\[\]])*\]\(([^)]+)\))|`[^`]+`]=])
local SCHEME_RE = re.compile([[^[a-zA-Z][a-zA-Z0-9+.-]*:]])
local PLAIN_ANGLE_RE = re.compile([[<([^<>\s]+)>]])
local FENCE_RE = re.compile([[^\s*(`{3,}|~{3,})]])
local PLAIN_SPECIAL = { README = true, LICENSE = true, NOTICE = true }

function M.check_relative_links(root)
    local findings = {}
    local root_abs = posix.realpath(root) or posix.abspath(root)
    local md_files = M.list_tracked_markdown(root)

    for fi = 1, #md_files do
        local md_rel = md_files[fi]
        local lines = M.read_lines(root, md_rel)
        if lines ~= nil then
            local md_parent = posix.dirname(posix.join(root, md_rel))
            local in_fence = false
            local plain = posix.basename(md_rel) == "README"

            for idx = 1, #lines do
                local line = lines[idx]
                local skip_line = false
                local targets = {}

                if plain then
                    if line:sub(1, 4) == "    " then
                        skip_line = true
                    else
                        local raw_list = PLAIN_ANGLE_RE:findall(line)
                        for j = 1, #raw_list do
                            local t = raw_list[j]
                            if t:find("/", 1, true) or t:find(".", 1, true) or PLAIN_SPECIAL[t] then
                                targets[#targets + 1] = t
                            end
                        end
                    end
                else
                    for m in MD_TOKEN_RE:finditer(line) do
                        local g2 = m:group(2)
                        if g2 ~= nil then
                            targets[#targets + 1] = g2
                        end
                    end
                end

                if not skip_line then
                    if FENCE_RE:match(line) then
                        in_fence = not in_fence
                    elseif not in_fence then
                        for j = 1, #targets do
                            local raw_target = targets[j]
                            local target = trim(raw_target):gsub("^<+", ""):gsub(">+$", "")
                            if target ~= "" then
                                target = target:match("^(%S+)") or ""
                                if target ~= ""
                                    and target:sub(1, 1) ~= "#"
                                    and not SCHEME_RE:match(target)
                                    and target:sub(1, 1) ~= "/" then
                                    local hash = target:find("#", 1, true)
                                    local path_part = trim(hash and target:sub(1, hash - 1) or target)
                                    if path_part ~= "" then
                                        local resolved = posix.join(md_parent, path_part)
                                        if not posix.exists(resolved) then
                                            local resolved_abs = posix.abspath(resolved)
                                            local rel = posix.relpath(resolved_abs, root_abs)
                                            local expected_rel
                                            if rel == ".." or rel:sub(1, 3) == "../" then
                                                expected_rel = path_part
                                            else
                                                expected_rel = rel
                                            end
                                            local rt = trim(raw_target)
                                            findings[#findings + 1] = M.format_finding(
                                                md_rel, idx, "Relative links",
                                                string.format("broken relative link '%s'", rt),
                                                string.format("target '%s' to exist", expected_rel),
                                                string.format("update link '%s' on %s:%d or create '%s'",
                                                    rt, md_rel, idx, expected_rel)
                                            )
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    return findings
end

-- ---------------------------------------------------------------------------
-- 7. Lane table
-- ---------------------------------------------------------------------------

local function is_table_sep(s)
    return s:match("^[%-: ]+$") ~= nil
end

function M.check_lane_table(root)
    local findings = {}
    local agents_rel = "AGENTS.md"
    local lines = M.read_lines(root, agents_rel)
    if lines == nil then
        return {
            M.format_finding(
                agents_rel, 1, "Lane table",
                "missing AGENTS.md",
                "'## Lanes' table with existing repository paths",
                "restore AGENTS.md"
            ),
        }
    end

    local in_lanes = false
    local lanes_line = 1
    local checked_any = false
    for idx = 1, #lines do
        local line = lines[idx]
        if line:sub(1, 8) == "## Lanes" then
            in_lanes = true
            lanes_line = idx
        elseif in_lanes and line:sub(1, 3) == "## " then
            break
        elseif in_lanes and trim(line):sub(1, 1) == "|" then
            local stripped = trim(line):gsub("^|+", ""):gsub("|+$", "")
            local cells = {}
            local pos = 1
            while true do
                local bar = stripped:find("|", pos, true)
                if not bar then
                    cells[#cells + 1] = trim(stripped:sub(pos))
                    break
                end
                cells[#cells + 1] = trim(stripped:sub(pos, bar - 1))
                pos = bar + 1
            end
            if #cells >= 2 then
                local lane_name = cells[1]
                if lane_name ~= "Lane" and lane_name ~= "" and not is_table_sep(lane_name) then
                    local paths = BACKTICK_RE:findall(cells[2])
                    for j = 1, #paths do
                        local raw_path = paths[j]
                        checked_any = true
                        local clean = raw_path:gsub("/+$", "")
                        local target = posix.join(root, clean)
                        if not posix.exists(target) then
                            findings[#findings + 1] = M.format_finding(
                                agents_rel, idx, "Lane table",
                                string.format("lane '%s' lists missing path '%s'", lane_name, raw_path),
                                string.format("path '%s' to exist in repository", raw_path),
                                string.format("update the %s lane row on %s:%d or create '%s'",
                                    lane_name, agents_rel, idx, raw_path)
                            )
                        end
                    end
                end
            end
        end
    end

    if not checked_any then
        findings[#findings + 1] = M.format_finding(
            agents_rel, lanes_line, "Lane table",
            "no lane paths found under '## Lanes'",
            "a Markdown table listing lane paths in backticks",
            "restore the '## Lanes' table in AGENTS.md"
        )
    end

    return findings
end

-- ---------------------------------------------------------------------------
-- 8. Pager tests on fixtures
-- ---------------------------------------------------------------------------

local LIVE_CORPUS_SH_RE = re.compile([=["\$root/knowledge"|"\$knowledge"]=])
local PTY_LAUNCH_SH_RE = re.compile([=[^'\s|(?:lua|luajit|tam-moon)\s+"\$here/]=])

local LIVE_CORPUS_LUA_RE = re.compile([[(?:root\s*\.\.\s*["']/knowledge["']|posix\.join\(\s*root\s*,\s*["']knowledge["']\s*\)|\bknowledge_dir\b)]])
local PTY_LAUNCH_LUA_RE = re.compile([[\b(?:pty_spawn|pager_screen|run_pty|open_pager)\b]])

function M.check_pager_fixtures(root)
    -- Interactive tests in tests/run.lua and tests/run_parts/*.lua (or legacy tests/run.sh)
    -- must read tests/fixtures/, not the live corpus, so a page edit cannot break a command test.
    -- A deliberate exception carries '-- live-corpus: <reason>' or '# live-corpus: <reason>' on the line before.
    local findings = {}
    local run_rel = resolve_test_runner(root)
    if run_rel == nil then
        return findings
    end
    local targets = { run_rel }
    if run_rel == "tests/run.lua" then
        local parts_dir = posix.join(root, "tests", "run_parts")
        if posix.is_dir(parts_dir) then
            local entries = posix.listdir(parts_dir) or {}
            table.sort(entries)
            for i = 1, #entries do
                if entries[i]:sub(-4) == ".lua" then
                    targets[#targets + 1] = "tests/run_parts/" .. entries[i]
                end
            end
        end
    end

    for t = 1, #targets do
        local rel = targets[t]
        local lines = M.read_lines(root, rel)
        if lines ~= nil then
            local is_lua = rel:sub(-4) == ".lua"
            local launch_re = is_lua and PTY_LAUNCH_LUA_RE or PTY_LAUNCH_SH_RE
            local corpus_re = is_lua and LIVE_CORPUS_LUA_RE or LIVE_CORPUS_SH_RE
            local comment_hint = is_lua and "'-- live-corpus: <reason>'" or "'# live-corpus: <reason>'"

            for idx = 1, #lines do
                local line = lines[idx]
                if launch_re:search(line) and corpus_re:search(line) then
                    local prev = idx > 1 and lines[idx - 1] or ""
                    if not prev:find("live-corpus:", 1, true) then
                        findings[#findings + 1] = M.format_finding(
                            rel, idx, "Pager fixtures",
                            "an interactive test reads the live corpus",
                            "a root under tests/fixtures/ (for example tests/fixtures/guide)",
                            string.format("point the test on %s:%d at a fixture, or put %s on the line before it",
                                rel, idx, comment_hint)
                        )
                    end
                end
            end
        end
    end
    return findings
end

-- ---------------------------------------------------------------------------
-- 9. No Python
-- ---------------------------------------------------------------------------

local NO_PYTHON_SKIP_DIRS = {
    [".git"] = true,
    ["__pycache__"] = true,
    ["build"] = true,
    ["knowledge"] = true,
    ["docs"] = true,
    ["work"] = true,
    ["bugs"] = true,
    ["reviews"] = true,
}

function M.check_no_python(root)
    local findings = {}
    local function scan(rel_dir)
        local dir = rel_dir == "" and root or posix.join(root, rel_dir)
        local entries = posix.listdir(dir)
        if not entries then return end
        table.sort(entries)
        for i = 1, #entries do
            local name = entries[i]
            local rel = rel_dir == "" and name or (rel_dir .. "/" .. name)
            local full = posix.join(dir, name)
            local st = posix.lstat(full)
            if st then
                if st.is_dir then
                    if not (rel_dir == "" and NO_PYTHON_SKIP_DIRS[name]) and name ~= ".git" and name ~= "__pycache__" then
                        scan(rel)
                    end
                elseif st.is_file then
                    if name:sub(-3) == ".py" then
                        findings[#findings + 1] = M.format_finding(
                            rel, 1, "No Python",
                            "Python file found in tam-bud",
                            "Lua 5.5 (.lua) or shell script; no Python files in tam-bud",
                            "rewrite " .. rel .. " in Lua 5.5 or remove it"
                        )
                    else
                        local f = io.open(full, "rb")
                        if f then
                            local first = f:read("*l")
                            f:close()
                            if first and first:sub(1, 2) == "#!" and first:lower():find("python", 1, true) then
                                findings[#findings + 1] = M.format_finding(
                                    rel, 1, "No Python",
                                    "Python shebang found: " .. first,
                                    "Lua 5.5 (#!/usr/bin/env lua5.5) or POSIX sh shebang",
                                    "rewrite " .. rel .. " in Lua 5.5"
                                )
                            end
                        end
                    end
                end
            end
        end
    end
    scan("")
    return findings
end

function M.check_repo(root)
    local findings = {}
    local checks = {
        M.check_command_version,
        M.check_corpus_version,
        M.check_build_inputs,
        M.check_plan_index,
        M.check_repo_map,
        M.check_relative_links,
        M.check_lane_table,
        M.check_pager_fixtures,
        M.check_no_python,
    }
    for i = 1, #checks do
        local list = checks[i](root)
        for j = 1, #list do
            findings[#findings + 1] = list[j]
        end
    end
    return findings
end

local function print_usage(stream)
    stream:write("usage: check-repo.lua [-h] [--root ROOT]\n\nCheck copied repository facts for drift.\n")
end

function M.main(argv)
    local ok_cli, opts = pcall(cli.parse, argv or {}, {
        flags = { help = true },
        options = { root = true },
        shorts = { h = "help" },
    })
    if not ok_cli then
        io.stderr:write("check-repo: " .. tostring(opts) .. "\n")
        return 2
    end
    if opts.help then
        print_usage(io.stdout)
        return 0
    end
    local root = opts.root and posix.abspath(opts.root) or posix.dirname(posix.abspath(DIR))
    local findings = M.check_repo(root)
    for i = 1, #findings do
        io.stdout:write(findings[i] .. "\n")
    end
    return #findings > 0 and 1 or 0
end

local is_main = arg and arg[0] and arg[0]:match("check%-repo%.lua$")
if is_main then
    local argv = {}
    for i = 1, #arg do argv[i] = arg[i] end
    os.exit(M.main(argv))
end

return M
