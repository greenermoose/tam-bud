#!/usr/bin/env lua5.5
-- build-index.lua: Extract metadata from knowledge HTML files and generate
-- knowledge/index.tsv, its companion projections, and knowledge/index.json.

local script_dir = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
package.path = script_dir .. "/?.lua;" .. script_dir .. "/lib/?.lua;" .. script_dir .. "/../../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local bit = require("bit")
local posix = require("tam.posix")
local re = require("tam.re")
local json = require("tam.json")
local html = require("html")
local proc = require("tam.proc")
local cli = require("tam.cli")
local search_tokens = require("search_tokens")

local M = {}

M.LEVELS = { "novice", "learner", "expert" }
M.LEVEL_SET = { novice = true, learner = true, expert = true }
M.CANONICAL_LEVELS = { "novice", "learner", "expert" }
M.SUBJECTS = { "hardware", "systems", "terminal", "networking", "security", "programming", "desktop", "tamlinux" }
M.TRACKS = {
    "hardware", "systems", "terminal", "networking", "security", "programming", "desktop", "tamlinux",
    "paths", "glossary", "bibliography", "skills", "help", "install", "learn", "use", "maintain", "improve",
}
M.TRACK_SET = {}
for i = 1, #M.TRACKS do M.TRACK_SET[M.TRACKS[i]] = true end

M.KINDS = {
    tutorial = true, ["how-to"] = true, reference = true, explanation = true,
    path = true, hub = true, glossary = true, bibliography = true,
}

M.D221_PILOT_PAGES = {}
for _, p in ipairs({
    "terminal/shell/pipelines.html", "terminal/shell/index.html", "terminal/shell/jobs.html",
    "security/permissions.html", "systems/storage/hierarchy.html",
    "systems/maintenance/updates.html", "systems/maintenance/index.html",
    "systems/recovery/rollback.html", "desktop/navigation/index.html",
    "desktop/navigation/meta-key.html", "desktop/navigation/workspaces.html",
    "networking/connections.html", "systems/maintenance/logs.html",
    "help/documentation.html", "desktop/navigation/voice.html",
    "desktop/navigation/voice-commands.html", "desktop/tasks/screenshots.html",
    "desktop/tasks/clipboard.html", "desktop/tasks/notifications.html",
    "desktop/tasks/audio.html", "desktop/tasks/bluetooth.html",
    "desktop/tasks/displays.html", "desktop/tasks/keyboard-touchpad.html",
    "desktop/tasks/lock-and-idle.html", "desktop/tasks/night-light.html",
    "systems/recovery/recovery.html", "systems/power.html",
    "systems/boot/boot.html", "systems/boot/boot-recovery.html",
    "systems/recovery/snapper.html", "systems/recovery/checkpoint.html",
    "systems/maintenance/resources.html", "programming/efficiency.html",
    "systems/memory-compression.html", "terminal/configuration.html",
    "programming/scripting.html", "programming/c/toolchains.html",
    "programming/ai/local-inference.html", "hardware/foundations/matter-and-energy.html",
    "hardware/foundations/circuits-and-power.html", "hardware/foundations/digital-logic.html",
    "hardware/architecture/computer-architecture.html", "hardware/architecture/instruction-cycle.html",
    "programming/assembly.html", "hardware/signals/serial-and-parallel.html",
    "hardware/signals/cables-and-signaling.html", "networking/communication-protocols.html",
    "hardware/signals/error-detection-and-correction.html", "hardware/diagnostics/hardware-diagnostics.html",
    "hardware/displays/computer-graphics.html", "hardware/architecture/gpu-architecture.html",
    "hardware/displays/display-cables.html", "hardware/displays/display-history.html",
    "desktop/session/compositors.html", "systems/kernel-and-processes.html",
    "systems/storage/filesystems.html", "systems/init.html",
    "tamlinux/development/package-versions.html", "programming/c/c11.html",
    "terminal/ttys-and-virtual-consoles.html", "desktop/session/sddm.html",
    "desktop/session/evdev.html", "systems/packages/packaging.html",
    "systems/packages/nix.html", "tamlinux/design/distros.html",
    "tamlinux/development/patches.html", "systems/virtualization.html",
    "programming/interfaces/toolkits.html", "terminal/terminfo-and-termcap.html",
    "programming/interfaces/ncurses.html", "desktop/appearance/fonts.html",
    "desktop/appearance/themes.html", "programming/lua.html",
    "tamlinux/design/philosophy.html", "hardware/energy/sustainability.html",
    "tamlinux/development/ai.html", "help/tam.html", "help/practice.html",
    "help/manuals.html", "tamlinux/development/tam.html",
    -- Legacy pilot paths
    "shell/pipelines.html", "shell/index.html", "shell/jobs.html",
    "filesystem/permissions.html", "filesystem/index.html",
    "maintain/updates.html", "maintain/index.html", "maintain/rollback.html",
    "desktop/index.html", "desktop/meta-key.html", "desktop/workspaces.html",
    "hardware/networking.html", "maintain/logs.html", "learn/documentation.html",
    "desktop/voice.html", "desktop/voice-commands.html",
    "use/desktop/screenshots.html", "use/desktop/clipboard.html",
    "use/desktop/notifications.html", "use/desktop/audio.html",
    "use/desktop/bluetooth.html", "use/desktop/displays.html",
    "use/desktop/keyboard-touchpad.html", "use/desktop/lock-and-idle.html",
    "use/desktop/night-light.html", "maintain/recovery.html",
    "maintain/power.html", "maintain/boot.html", "maintain/boot-recovery.html",
    "maintain/snapper.html", "maintain/checkpoint.html", "hardware/resources.html",
    "improve/efficiency.html", "improve/zram.html", "improve/terminal.html",
    "improve/scripting.html", "improve/toolchains.html", "improve/ai-performance.html",
    "ecosystem/matter-and-energy.html", "ecosystem/circuits-and-power.html",
    "ecosystem/digital-logic.html", "ecosystem/computer-architecture.html",
    "ecosystem/instruction-cycle.html", "ecosystem/assembly.html",
    "ecosystem/serial-and-parallel.html", "ecosystem/cables-and-signaling.html",
    "ecosystem/communication-protocols.html", "ecosystem/error-detection-and-correction.html",
    "ecosystem/hardware-diagnostics.html", "ecosystem/computer-graphics.html",
    "ecosystem/gpu-architecture.html", "ecosystem/display-cables.html",
    "ecosystem/display-history.html", "ecosystem/compositors.html",
    "ecosystem/kernel-and-processes.html", "ecosystem/filesystems.html",
    "ecosystem/init.html", "ecosystem/package-versions.html", "ecosystem/c11.html",
    "ecosystem/ttys-and-virtual-consoles.html", "ecosystem/sddm.html",
    "ecosystem/evdev.html", "ecosystem/packaging.html", "ecosystem/nix.html",
    "ecosystem/distros.html", "ecosystem/patches.html", "ecosystem/virtualization.html",
    "ecosystem/toolkits.html", "ecosystem/terminfo-and-termcap.html",
    "ecosystem/ncurses.html", "ecosystem/fonts.html", "ecosystem/themes.html",
    "ecosystem/lua.html", "ecosystem/philosophy.html", "ecosystem/sustainability.html",
    "ecosystem/ai.html", "learn/tam.html", "learn/practice.html",
    "man/index.html", "tam.html",
}) do M.D221_PILOT_PAGES[p] = true end

M.TOPIC_RE = re.compile("^[a-z0-9][a-z0-9-]*$")
M.SUMMARY_MAX = 160
M.SEARCH_TERMS_MAX = 32
M.SEARCH_WEIGHTS = { topic = 7, title = 6, summary = 4, keyword = 5, text = 1, boost = 20 }
M.SEARCH_TEXT_WEIGHT_CAP = 3

M.PATH_CATEGORIES = {
    "start-here", "understand-computer", "keep-running",
    "connect", "stay-safe", "write-software", "improve-work",
}
M.PATH_CATEGORY_RANK = {}
for i = 1, #M.PATH_CATEGORIES do M.PATH_CATEGORY_RANK[M.PATH_CATEGORIES[i]] = i end

local TITLE_RE = re.compile([[<title>(.*?)</title>]], bit.bor(re.I, re.S))
local H1_RE = re.compile([[<h1>(.*?)</h1>]], bit.bor(re.I, re.S))
local META_TAG_RE = re.compile([=[<meta\b(?:[^>"'/]|"[^"]*"|'[^']*')*>]=], re.I)
local LEVEL_TAG_RE = re.compile([=[<(section|aside|p|li|pre|details|div|table)\b(?:[^>"']|"[^"]*"|'[^']*')*>]=], re.I)
local BREADCRUMB_RE = re.compile([=[<nav[^>]*\baria-label\s*=\s*["']Breadcrumb["'][^>]*>(.*?)</nav>]=], bit.bor(re.I, re.S))
local LINK_RE = re.compile([=[<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>]=], bit.bor(re.I, re.S))
local PATH_H2_RE = re.compile([[<h2\b[^>]*>(.*?)</h2>]], bit.bor(re.I, re.S))
local PATH_STAGE_RE = re.compile([=[^(Stage\s+(\d+)\s*:|\s*(\d+)\.)\s*(.*)$]=], bit.bor(re.I, re.S))
local PATH_LEVEL_RE = re.compile("^level=[0-3]$")
local PATH_DETAILS_RE = re.compile([[<details\b([^>]*)>(.*?)</details>]], bit.bor(re.I, re.S))
local PATH_HREF_RE = re.compile([=[<a\b[^>]*href\s*=\s*["']([^"']+)["']]=], re.I)
local PATH_ANCHOR_RE = re.compile([[<a\b([^>]*)>(.*?)</a>]], bit.bor(re.I, re.S))
local PATH_STATE_RE = re.compile([[<strong>\s*Expected sandbox state:\s*</strong>\s*(.*?)(?:</p>|$)]], bit.bor(re.I, re.S))
local SUMMARY_TAG_RE = re.compile([[<summary\b[^>]*>(.*?)</summary>]], bit.bor(re.I, re.S))
local ASIDE_RE = re.compile([[<aside\b([^>]*)>(.*?)</aside>]], bit.bor(re.I, re.S))
local STUCK_RE = re.compile([[<strong>\s*If you're stuck:\s*</strong>]], re.I)
local TIME_RE = re.compile([[<strong>\s*Time\s*:</strong>\s*About\s+(\d+)\s+minutes?]], re.I)
local SKILL_ID_RE = re.compile([[^[a-z][a-z0-9-]*\.(novice|learner|expert)$]])
local BIB_ID_RE = re.compile("^[a-z][a-z0-9-]*$")
local CLASS_ATTR_RE = re.compile([=[class\s*=\s*["']([^"']*)["']]=], re.I)
local HREF_ATTR_RE = re.compile([=[href\s*=\s*["']([^"']*)["']]=], re.I)
local PATH_NON_PAGES = { "glossary/", "bibliography/", "paths/", "learn/glossary/", "learn/bibliography/", "learn/paths/" }
local PATH_TIME_BY_STAGES = { [3] = 30, [4] = 40, [5] = 50, [6] = 60 }

local function trim(s) return (s or ""):match("^%s*(.-)%s*$") end
local function starts_with(s, pref) return s:sub(1, #pref) == pref end
local function starts_with_any(s, prefs)
    for i = 1, #prefs do
        if starts_with(s, prefs[i]) then return true end
    end
    return false
end

local function split_ws(s)
    local out = {}
    for w in (s or ""):gmatch("%S+") do out[#out + 1] = w end
    return out
end

local function has_val(list, val)
    for i = 1, #list do if list[i] == val then return true end end
    return false
end

local function py_repr(s)
    return "'" .. tostring(s):gsub("\\", "\\\\"):gsub("'", "\\'") .. "'"
end

local function parse_ver_pair(v)
    local a, b = tostring(v or ""):match("^(%d+)%.(%d+)")
    if not a then return 0, 0 end
    return tonumber(a), tonumber(b)
end

local function ver_ge(v, maj, min)
    local a, b = parse_ver_pair(v)
    return a > maj or (a == maj and b >= min)
end

local function strip_tags(s)
    return trim((s or ""):gsub("<[^>]+>", ""))
end

local function path_plain(fragment)
    return trim(html.unescape((fragment or ""):gsub("<[^>]+>", "")))
end

local function class_tokens(attrs)
    local m = CLASS_ATTR_RE:search(attrs or "")
    return m and split_ws(m:group(1)) or {}
end

local function clean_tsv(val)
    return trim((val or ""):gsub("[\t\r\n]+", " "))
end

local function utf8_len(s)
    local n = 0
    for i = 1, #s do
        local b = s:byte(i)
        if b < 0x80 or b >= 0xc0 then n = n + 1 end
    end
    return n
end

-- ============================================================================
-- Validation Configuration
-- ============================================================================
-- Controls whether specific validations are errors, warnings, or disabled.
-- Page-level opt-out: <meta name="validation-skip-KEY" content="true">
-- Keys: failure-branch, next-paths, opening-fields, stuck-note, checkpoints,
--       glossary-links, checkpoint-quiz, skill-ids, strict-structure
local VALIDATION_CONFIG = {
    -- Critical structure errors (always enforced)
    strict_structure = "error",

    -- Warnings with page-level opt-out
    failure_branch = "warn",        -- failure branch needs manuals page
    next_paths = "warn",            -- Next paths needs internal link
    opening_fields = "warn",        -- path opening needs Outcome/Prerequisites/Time
    stuck_note = "warn",            -- If you're stuck note missing
    checkpoints = "warn",           -- checkpoint needs expected sandbox state
    glossary_links = "warn",        -- dfn requires glossary link
    checkpoint_quiz = "warn",       -- stage needs checkpoint quiz
    skill_ids = "warn",             -- unknown skill ID

    -- Opt-out metadata prefix
    optout_prefix = "validation-skip-",
}

-- Check if page has opt-out for a validation key
local function page_optout(root, rel, key)
    local text = posix.read_file(posix.join(root, "knowledge", rel))
    if not text then return false end
    local pattern = '<meta name="' .. VALIDATION_CONFIG.optout_prefix .. key .. '" content="true">'
    return text:find(pattern, 1, true) ~= nil
end

-- Report function: adds to errors or warnings based on config and page opt-out
local function report(errors, warnings, root, rel, key, message)
    local config = VALIDATION_CONFIG[key]
    if config == "error" then
        errors[#errors + 1] = rel .. ": " .. message
        return
    end
    if config == "warn" then
        if not page_optout(root, rel, key) then
            warnings[#warnings + 1] = rel .. ": " .. message
        end
        return
    end
    -- "off" or unknown: skip
end

function M.extract_attr(tag, attr)
    local pat = re.compile([[(?<![\w-])]] .. re.escape(attr) .. [=[(?:\s*=\s*["']([^"']*)["'])]=], re.I)
    local m = pat:search(tag)
    return m and trim(m:group(1)) or nil
end

function M.split_list(content)
    local out = json.array()
    for part in ((content or "") .. ","):gmatch("([^,]*),") do
        local t = trim(part)
        if t ~= "" then out[#out + 1] = t end
    end
    return out
end

function M.write_if_changed(path, content)
    local existing = posix.read_file(path)
    if existing ~= content then
        assert(posix.write_file(path, content))
    end
end

function M.load_all_git_page_revisions(root)
    local revisions = {}
    local seed_path = posix.join(root, "knowledge/revisions.json")
    local seed_text = posix.read_file(seed_path)
    if seed_text then
        local ok, data = pcall(json.decode, seed_text)
        if ok and type(data) == "table" then
            for k, v in pairs(data) do revisions[k] = v end
        end
    end
    if not posix.exists(posix.join(root, ".git")) then return revisions end
    local res = proc.run({
        "git", "-C", root, "log", "--name-only", "--format=COMMIT:%cd",
        "--date=format:%Y-%m-%d %H:%M", "--", "knowledge",
    }, { capture = true })
    if res.code == 0 and res.stdout ~= "" then
        local counts, dates = {}, {}
        local cur_date = nil
        for line in res.stdout:gmatch("[^\n]+") do
            local trimmed = trim(line)
            if trimmed ~= "" then
                if starts_with(trimmed, "COMMIT:") then
                    cur_date = trimmed:sub(8)
                elseif starts_with(trimmed, "knowledge/") then
                    local rel = trimmed:sub(11)
                    counts[rel] = (counts[rel] or 0) + 1
                    if not dates[rel] and cur_date then
                        dates[rel] = cur_date
                    end
                end
            end
        end
        for rel, cnt in pairs(counts) do
            revisions[rel] = { cnt, dates[rel] or "" }
        end
    end
    return revisions
end

local function mtime_utc(path)
    local st = posix.stat(path)
    if not st then return "unknown" end
    return os.date("!%Y-%m-%d %H:%M", st.mtime_sec)
end

function M.git_page_revision(root, path, rel_path, git_cache)
    if git_cache ~= nil then
        local cached = git_cache[rel_path]
        if cached then
            local rev = cached[1] or 1
            local updated = cached[2] or ""
            if rev <= 0 then rev = 1 end
            if updated == "" then updated = mtime_utc(path) end
            return rev, updated
        else
            return 1, mtime_utc(path)
        end
    end
    local git_rel = "knowledge/" .. rel_path
    local rev = 0
    local updated = ""
    if posix.exists(posix.join(root, ".git")) then
        local c = proc.run({ "git", "-C", root, "rev-list", "--count", "HEAD", "--", git_rel }, { capture = true })
        if c.code == 0 then
            local n = tonumber(trim(c.stdout))
            if n then rev = n end
        end
        if rev > 0 then
            local d = proc.run({
                "git", "-C", root, "log", "-1", "--format=%cd",
                "--date=format:%Y-%m-%d %H:%M", "--", git_rel,
            }, { capture = true })
            if d.code == 0 then updated = trim(d.stdout) end
        end
    end
    if rev <= 0 then rev = 1 end
    if updated == "" then updated = mtime_utc(path) end
    return rev, updated
end

local function path_prerequisite_html(fragment, knowledge)
    fragment = fragment or ""
    local pieces = {}
    local cursor = 1
    for m in PATH_ANCHOR_RE:finditer(fragment) do
        local s, e = m:span(0)
        pieces[#pieces + 1] = html.escape(html.unescape(fragment:sub(cursor, s - 1)), true)
        local hm = HREF_ATTR_RE:search(m:group(1))
        local target = ""
        if hm then
            target = hm:group(1):gsub("#.*$", ""):gsub("%?.*$", "")
        end
        local label = path_plain(m:group(2))
        local pid = ""
        if (starts_with(target, "paths/") or starts_with(target, "learn/paths/"))
                and posix.is_file(posix.join(knowledge, target)) then
            local cand = posix.basename(target):gsub("%.html$", "")
            if M.TOPIC_RE:match(cand) then pid = cand end
        end
        if pid ~= "" then
            pieces[#pieces + 1] = string.format('<a href="tam:path?id=%s">%s</a>', pid, html.escape(label, true))
        else
            pieces[#pieces + 1] = html.escape(label, true)
        end
        cursor = e + 1
    end
    pieces[#pieces + 1] = html.escape(html.unescape(fragment:sub(cursor)), true)
    return trim(table.concat(pieces))
end

local function path_field_re(label)
    return re.compile([[<strong>\s*]] .. label .. [[\s*:</strong>\s*(.*?)</p>]], bit.bor(re.I, re.S))
end

function M.extract_path_presentation(text, knowledge)
    local first = PATH_H2_RE:search(text)
    local opening = first and text:sub(1, first:start(0) - 1) or text
    local raw, fields = {}, {}
    for _, pair in ipairs({ { "Outcome", "outcome" }, { "Prerequisites", "prerequisites" }, { "Time", "time" } }) do
        local m = path_field_re(pair[1]):search(opening)
        raw[pair[2]] = m and m:group(1) or ""
        fields[pair[2]] = path_plain(raw[pair[2]])
    end
    fields.prerequisites_html = path_prerequisite_html(raw.prerequisites, knowledge)
    return fields
end

function M.parse_page(root, path, rel_path, errors, git_cache, text)
    if text == nil then
        text = posix.read_file(path) or ""
    end
    local m_title = TITLE_RE:search(text)
    local title = m_title and html.unescape(trim(m_title:group(1))) or ""
    local m_h1 = H1_RE:search(text)
    local h1 = m_h1 and trim(m_h1:group(1)) or ""
    if title == "" then title = h1 end

    local topic, summary, parent = nil, nil, nil
    local keywords = json.array()
    local levels = json.array({ "novice" })
    local track = "use"
    local prereqs = json.array()
    local page_kind = ""
    local skills = json.array()
    local paths = json.array()
    local search_boost = json.array()
    local search_exclude = json.array()
    local path_category, path_order = "", ""
    local path_outcome, path_prerequisites, path_time = "", "", ""

    for m in META_TAG_RE:finditer(text) do
        local tag = m:group(0)
        local name = M.extract_attr(tag, "name")
        local content = M.extract_attr(tag, "content")
        if name and content ~= nil then
            content = html.unescape(content)
            local nl = name:lower()
            if nl == "topic" then
                topic = trim(content)
                if topic == "" then
                    errors[#errors + 1] = rel_path .. ": topic meta is empty; every page needs a stable ID"
                elseif not M.TOPIC_RE:match(topic) then
                    errors[#errors + 1] = rel_path .. ": topic " .. py_repr(topic) ..
                        " is not a slug (lowercase letters, digits and hyphens)"
                end
            elseif nl == "summary" then
                local raw_summary = content
                summary = trim(raw_summary)
                if summary == "" then
                    errors[#errors + 1] = rel_path .. ": summary meta is empty; every page needs a one-line description"
                elseif raw_summary:find("\n", 1, true) or raw_summary:find("\r", 1, true) then
                    errors[#errors + 1] = rel_path .. ": summary must be one line"
                elseif utf8_len(summary) > M.SUMMARY_MAX then
                    errors[#errors + 1] = string.format("%s: summary is %d characters; maximum is %d",
                        rel_path, utf8_len(summary), M.SUMMARY_MAX)
                end
            elseif nl == "keywords" then
                for _, v in ipairs(M.split_list(content)) do keywords[#keywords + 1] = v end
            elseif nl == "level" then
                -- ignored
            elseif nl == "track" then
                track = trim(content):lower()
                if not M.TRACK_SET[track] and not (rel_path == "index.html" and track == "") then
                    errors[#errors + 1] = rel_path .. ": unknown track " .. py_repr(track) ..
                        " (expected " .. table.concat(M.TRACKS, ", ") .. ")"
                end
            elseif nl == "parent" then
                parent = trim(content)
            elseif nl == "prereqs" then
                for _, v in ipairs(M.split_list(content)) do prereqs[#prereqs + 1] = v end
            elseif nl == "kind" then
                page_kind = trim(content)
            elseif nl == "skills" then
                for _, v in ipairs(M.split_list(content)) do skills[#skills + 1] = v end
            elseif nl == "path-category" then
                path_category = trim(content):lower()
            elseif nl == "path-order" then
                path_order = trim(content)
            elseif nl == "search-boost" then
                for _, v in ipairs(M.split_list(content)) do search_boost[#search_boost + 1] = v end
            elseif nl == "search-exclude" then
                for _, v in ipairs(M.split_list(content)) do search_exclude[#search_exclude + 1] = v end
            elseif nl == "paths" then
                local seen_pp = {}
                for _, p in ipairs(paths) do seen_pp[p.id] = true end
                for _, item in ipairs(M.split_list(content)) do
                    local col = item:find(":", 1, true)
                    local pid = col and trim(item:sub(1, col - 1)) or trim(item)
                    local step_raw = col and trim(item:sub(col + 1)) or ""
                    if not col or not M.TOPIC_RE:match(pid) then
                        errors[#errors + 1] = rel_path .. ": path entry " .. py_repr(item) ..
                            " must be '<path-id>:<step>' with slug path ID"
                    elseif not step_raw:match("^%d+$") or tonumber(step_raw) < 1 then
                        errors[#errors + 1] = rel_path .. ": path step in " .. py_repr(item) ..
                            " must be a positive integer"
                    elseif seen_pp[pid] then
                        errors[#errors + 1] = rel_path .. ": duplicate path ID " .. py_repr(pid) ..
                            " in paths metadata"
                    else
                        seen_pp[pid] = true
                        paths[#paths + 1] = { id = pid, step = tonumber(step_raw) }
                    end
                end
            end
        end
    end

    if topic == nil then
        errors[#errors + 1] = rel_path .. ": topic meta is missing; every page needs a stable ID"
    end
    if summary == nil then
        errors[#errors + 1] = rel_path .. ": summary meta is missing; every page needs a one-line description"
    end

    for m in LEVEL_TAG_RE:finditer(text) do
        local kind = m:group(1):lower()
        local val = M.extract_attr(m:group(0), "data-level")
        if val ~= nil then
            val = val:lower()
            if not M.LEVEL_SET[val] then
                errors[#errors + 1] = rel_path .. ": " .. kind .. " has unknown data-level " .. py_repr(val)
            end
        end
    end

    if not topic or topic == "" then
        local base = rel_path:gsub("%.html$", "")
        if base:sub(-6) == "/index" then
            topic = base:sub(1, -7)
        elseif base:find("/", 1, true) then
            topic = base:match("([^/]+)$")
        else
            topic = base
        end
    end
    if not summary or summary == "" then
        summary = title
    end

    if page_kind == "path" then
        local pres = M.extract_path_presentation(text, posix.join(root, "knowledge"))
        path_outcome = pres.outcome
        path_prerequisites = pres.prerequisites_html
        path_time = pres.time
    end

    local rev, updated = M.git_page_revision(root, path, rel_path, git_cache)
    return {
        topic = topic,
        path = rel_path,
        title = title,
        summary = summary,
        keywords = keywords,
        levels = levels,
        track = track,
        parent = parent or json.null,
        prereqs = prereqs,
        kind = page_kind,
        skills = skills,
        paths = paths,
        path_category = path_category,
        path_order = path_order,
        path_outcome = path_outcome,
        path_prerequisites = path_prerequisites,
        path_time = path_time,
        search_boost = search_boost,
        search_exclude = search_exclude,
        rev = rev,
        updated = updated,
    }
end

function M.breadcrumb_parts(text)
    local m = BREADCRUMB_RE:search(text)
    if not m then return nil end
    local body = m:group(1)
    local ancestors = {}
    for lm in LINK_RE:finditer(body) do
        ancestors[#ancestors + 1] = { lm:group(1), strip_tags(lm:group(2)) }
    end
    -- rfind('</a>')
    local last_close = nil
    local p = 1
    while true do
        local idx = body:find("</a>", p, true)
        if not idx then break end
        last_close = idx
        p = idx + 4
    end
    local tail = last_close and body:sub(last_close + 4) or body
    local current = trim(strip_tags(tail):gsub("^/+", ""))
    return { ancestors, current }
end

function M.physical_parent(rel, pages)
    if rel == "index.html" then return nil end
    if rel:sub(-11) == "/index.html" then return "index.html" end
    local section = rel:match("^([^/]+)/")
    if section then
        local si = section .. "/index.html"
        if pages[si] then return si end
    end
    return "index.html"
end

local function fmt_list_py(list)
    local out = {}
    for i = 1, #list do out[i] = py_repr(list[i]) end
    return "[" .. table.concat(out, ", ") .. "]"
end

local function load_volume0_pages(knowledge_dir)
    if not knowledge_dir then return nil end
    if posix.is_file(posix.join(knowledge_dir, "volume1-pages.tsv")) then
        return nil
    end
    local path = posix.join(knowledge_dir, "volume0-pages.tsv")
    local text = posix.read_file(path)
    if not text then return nil end
    local set = {}
    for line in text:gmatch("[^\n]+") do
        if line:sub(1, 1) ~= "#" then
            local p = trim(line:match("^([^\t]+)"))
            if p ~= "" and p ~= "volume0_path" then
                set[p] = true
            end
        end
    end
    return set
end

function M.check_hierarchy(knowledge_dir, entries, version, errors, warnings, pages)
    if not pages then
        pages = {}
        local files = posix.walk_files(knowledge_dir)
        for i = 1, #files do
            if files[i].rel:sub(-5) == ".html" then
                pages[files[i].rel] = { crumbs = M.breadcrumb_parts(posix.read_file(files[i].path) or "") }
            end
        end
    end
    local volume0 = load_volume0_pages(knowledge_dir)
    local by_path = {}
    for i = 1, #entries do by_path[entries[i].path] = entries[i] end
    local req_explicit = ver_ge(version, 0, 31)
    local parents = {}

    for i = 1, #entries do
        local entry = entries[i]
        local rel = entry.path
        local ep = (entry.parent ~= json.null and entry.parent ~= "") and entry.parent or nil
        if rel == "index.html" then
            if ep then
                errors[#errors + 1] = rel .. ": the guide root must not declare a parent"
            end
            parents[rel] = nil
        else
            if req_explicit and not ep then
                errors[#errors + 1] = rel .. ": corpus " .. version .. " requires explicit parent metadata"
            end
            local parent = ep or M.physical_parent(rel, pages)
            if not parent or (not pages[parent] and not (volume0 and volume0[parent])) then
                errors[#errors + 1] = rel .. ": parent " .. py_repr(parent) .. " does not name an existing page"
            end
            parents[rel] = parent
            entry.parent = parent or json.null
        end
    end

    for i = 1, #entries do
        local rel = entries[i].path
        local seen = {}
        local cur = rel
        while cur ~= nil and cur ~= "index.html" and not (volume0 and volume0[cur] and not pages[cur]) do
            if seen[cur] then
                errors[#errors + 1] = rel .. ": parent hierarchy contains a cycle at " .. py_repr(cur)
                break
            end
            seen[cur] = true
            cur = parents[cur]
            if cur == nil and rel ~= "index.html" then
                errors[#errors + 1] = rel .. ": parent hierarchy does not reach index.html"
                break
            end
        end
    end

    local function part_ancestor(rel)
        local cur = rel
        local seen = {}
        while cur ~= nil and cur ~= "index.html" do
            if seen[cur] then return "" end
            seen[cur] = true
            local p = parents[cur]
            if p == "index.html" then
                return by_path[cur] and by_path[cur].track or ""
            end
            cur = p
        end
        return ""
    end

    if req_explicit and by_path["index.html"] and by_path["index.html"].track ~= "" then
        errors[#errors + 1] = "index.html: the shared guide root must have an empty track"
    end
    for i = 1, #entries do
        local entry = entries[i]
        local rel = entry.path
        if rel ~= "index.html" then
            local home_track = part_ancestor(rel)
            if req_explicit and home_track ~= "" and entry.track ~= home_track then
                errors[#errors + 1] = rel .. ": track " .. py_repr(entry.track) ..
                    " does not match parent part " .. py_repr(home_track)
            end
        end
    end

    local page_rels = {}
    for rel in pairs(pages) do page_rels[#page_rels + 1] = rel end
    table.sort(page_rels)
    for i = 1, #page_rels do
        local rel = page_rels[i]
        local parts = pages[rel].crumbs
        if rel == "index.html" then
            if parts ~= nil and parts ~= json.null then
                errors[#errors + 1] = rel .. ": the guide index is the root and must not carry a breadcrumb"
            end
        elseif parts == nil or parts == json.null then
            errors[#errors + 1] = rel .. ": missing breadcrumb"
        else
            local chain = {}
            local cur = parents[rel]
            local seen = {}
            while cur ~= nil and not seen[cur] do
                seen[cur] = true
                chain[#chain + 1] = cur
                cur = parents[cur]
            end
            local want = { "index.html" }
            for j = #chain, 1, -1 do
                if chain[j] ~= "index.html" and (not volume0 or pages[chain[j]]) then
                    want[#want + 1] = chain[j]
                end
            end
            local got = {}
            for j = 1, #parts[1] do got[j] = parts[1][j][1] end
            local match = #got == #want
            if match then
                for j = 1, #got do if got[j] ~= want[j] then match = false; break end end
            end
            if not match then
                errors[#errors + 1] = string.format(
                    "%s: breadcrumb ancestor links %s do not match parent hierarchy %s",
                    rel, fmt_list_py(got), fmt_list_py(want))
            end
            if not parts[2] or parts[2] == "" then
                errors[#errors + 1] = rel .. ": breadcrumb current page label is empty"
            end
        end
    end
end

-- LearningHTML --------------------------------------------------------------

local VOID_TAGS = { meta = true, br = true, hr = true, img = true, link = true, input = true, wbr = true }
local SKIP_TEXT_TAGS = { head = true, script = true, style = true, nav = true }

function M.LearningHTML(text)
    local doc = {
        stack = {},
        refs = json.array(),
        reference_ids = json.array(),
        sections = json.array(),
        ids = json.array(),
        hrefs = json.array(),
        text = json.array(),
        headings = json.array(),
        anchors = json.array(),
        has_sandbox = false,
        has_quiz = false,
    }

    local function skipped_text()
        for i = 1, #doc.stack do
            if SKIP_TEXT_TAGS[doc.stack[i].tag] then return true end
        end
        return false
    end

    local handler = {}
    function handler:handle_starttag(tag, attrs_list)
        local attrs = html.attrs_dict(attrs_list)
        if tag == "tam-sandbox" then doc.has_sandbox = true end
        if tag == "details" and has_val(split_ws(attrs.class), "q") then doc.has_quiz = true end
        if attrs.href and attrs.href ~= "" then
            doc.hrefs[#doc.hrefs + 1] = attrs.href
        end
        if attrs.id and attrs.id ~= "" then
            doc.ids[#doc.ids + 1] = attrs.id
            doc.anchors[#doc.anchors + 1] = { name = html.unquote(attrs.id), source = "id" }
        end
        if attrs.name and attrs.name ~= "" and tag == "a" then
            doc.anchors[#doc.anchors + 1] = { name = html.unquote(attrs.name), source = "name" }
        end
        local classes = split_ws(attrs.class)
        if has_val(classes, "reference") then
            doc.reference_ids[#doc.reference_ids + 1] = attrs.id or ""
        end
        if VOID_TAGS[tag] then return end
        local node = {
            tag = tag, attrs = attrs, text = json.array(), links = json.array(),
            quiz = false, ["sandbox-example"] = false,
            ["first-time"] = false, tamlinux = false,
        }
        for i = 1, #doc.stack do
            local parent = doc.stack[i]
            if tag == "details" and has_val(classes, "q") then parent.quiz = true end
            if tag == "aside" and has_val(classes, "first-time") then parent["first-time"] = true end
            if tag == "aside" and has_val(classes, "tamlinux") then parent.tamlinux = true end
            if tag == "a" and attrs.href and attrs.href ~= "" then
                parent.links[#parent.links + 1] = attrs.href
            end
        end
        doc.stack[#doc.stack + 1] = node
    end

    function handler:handle_startendtag(tag, attrs_list)
        self:handle_starttag(tag, attrs_list)
        self:handle_endtag(tag)
    end

    function handler:handle_data(data)
        if not skipped_text() and trim(data) ~= "" then
            doc.text[#doc.text + 1] = data
        end
        for i = 1, #doc.stack do
            local t = doc.stack[i].text
            t[#t + 1] = data
        end
    end

    function handler:handle_endtag(tag)
        local n = #doc.stack
        for i = n, 1, -1 do
            if doc.stack[i].tag == tag then
                local nodes = {}
                for j = i, n do
                    nodes[#nodes + 1] = doc.stack[j]
                    doc.stack[j] = nil
                end
                if tag:match("^h[1-6]$") and not skipped_text() then
                    local label = trim(html.unescape(table.concat(nodes[1].text, " ")))
                    if label ~= "" then
                        doc.headings[#doc.headings + 1] = { text = label, tag = tag }
                    end
                end
                local sn = #doc.stack
                if tag == "out" and sn >= 2
                        and doc.stack[sn - 1].tag == "tam-sandbox"
                        and doc.stack[sn].tag == "tam-cmd"
                        and trim(doc.stack[sn].attrs.match) ~= ""
                        and trim(table.concat(nodes[1].text)) ~= "" then
                    for j = 1, sn - 2 do
                        doc.stack[j]["sandbox-example"] = true
                    end
                end
                for j = 1, #nodes do
                    local node = nodes[j]
                    if node.tag == "dfn" or node.tag == "cite" then
                        doc.refs[#doc.refs + 1] = node
                    end
                    if node.tag == "section" and node.attrs["data-level"] and node.attrs["data-level"] ~= "" then
                        doc.sections[#doc.sections + 1] = node
                    end
                end
                break
            end
        end
    end

    html.parse(text, handler)

    doc.heading_texts = json.array()
    for i = 1, #doc.headings do doc.heading_texts[i] = doc.headings[i].text end
    doc.search_text = table.concat(doc.text, " ")
    return doc
end

function M.document_fields(doc)
    return {
        refs = doc.refs,
        reference_ids = doc.reference_ids,
        sections = doc.sections,
        anchors = doc.anchors,
        heading_texts = doc.heading_texts,
        search_text = doc.search_text,
        has_sandbox = doc.has_sandbox or false,
        has_quiz = doc.has_quiz or false,
    }
end

function M.count_words(text)
    if type(text) == "table" then text = table.concat(text, " ") end
    local n = 0
    for _ in (text or ""):gmatch("%S+") do n = n + 1 end
    return n
end

-- One page's metrics input, from a parsed document (full LearningHTML doc
-- in the reference build, the pipeline's derived/learning row parts there).
function M.metric_page(path, kind, doc, hrefs)
    local page = {
        path = path, kind = kind or "",
        words = M.count_words(doc.search_text or doc.text),
        novice_words = 0, learner_words = 0, expert_words = 0,
        sandbox = doc.has_sandbox or false, quiz = doc.has_quiz or false,
        citations = 0, hrefs = hrefs or doc.hrefs or {},
    }
    for i = 1, #(doc.sections or {}) do
        local sec = doc.sections[i]
        local lvl = sec.attrs and sec.attrs["data-level"]
        if lvl == "novice" or lvl == "learner" or lvl == "expert" then
            page[lvl .. "_words"] = page[lvl .. "_words"] + M.count_words(sec.text)
        end
        if sec["sandbox-example"] then page.sandbox = true end
        if sec.quiz then page.quiz = true end
    end
    for i = 1, #(doc.refs or {}) do
        if doc.refs[i].tag == "cite" then page.citations = page.citations + 1 end
    end
    return page
end

local function metric_section(path)
    local first = path:match("^([^/]+)/") or "(root)"
    if first == "learn" then
        return path:match("^learn/([^/]+)/") or first
    end
    return first
end

local function blank_counts()
    return { pages = 0, words = 0, novice_words = 0, learner_words = 0,
        expert_words = 0, sandbox_pages = 0, quiz_pages = 0,
        orphan_pages = 0, cited_pages = 0, citations = 0 }
end

local function add_page(counts, page, orphan)
    counts.pages = counts.pages + 1
    counts.words = counts.words + page.words
    counts.novice_words = counts.novice_words + page.novice_words
    counts.learner_words = counts.learner_words + page.learner_words
    counts.expert_words = counts.expert_words + page.expert_words
    if page.sandbox then counts.sandbox_pages = counts.sandbox_pages + 1 end
    if page.quiz then counts.quiz_pages = counts.quiz_pages + 1 end
    if orphan then counts.orphan_pages = counts.orphan_pages + 1 end
    if page.citations > 0 then counts.cited_pages = counts.cited_pages + 1 end
    counts.citations = counts.citations + page.citations
end

local function median(values)
    if #values == 0 then return 0 end
    table.sort(values)
    local mid = math.floor((#values + 1) / 2)
    if #values % 2 == 1 then return values[mid] end
    return math.floor((values[mid] + values[mid + 1]) / 2)
end

-- Corpus metrics (P08): per-section page/word/level/sandbox/quiz/orphan/
-- source counts plus totals. Reported, never gated: counts are evidence
-- for a reviewer, not a target.
function M.page_metrics(pages)
    local known, inbound = {}, {}
    for i = 1, #pages do known[pages[i].path] = true end
    for i = 1, #pages do
        local from = pages[i]
        for j = 1, #from.hrefs do
            local href = from.hrefs[j]
            local external = href:find("://", 1, true)
                or href:match("^mailto:") or href:match("^man:")
                or href:match("^tam:") or href:match("^info:") or href:match("^tldr:")
            if not external then
                local target = href:gsub("%?.*$", ""):gsub("#.*$", "")
                if known[target] and target ~= from.path then inbound[target] = true end
            end
        end
    end

    local totals, substantive = blank_counts(), blank_counts()
    local by_section, expert_all, expert_sub = {}, {}, {}
    local orphan_paths = json.array()
    for i = 1, #pages do
        local page = pages[i]
        local name = metric_section(page.path)
        local orphan = not inbound[page.path]
        by_section[name] = by_section[name] or blank_counts()
        add_page(by_section[name], page, orphan)
        add_page(totals, page, orphan)
        if orphan then orphan_paths[#orphan_paths + 1] = page.path end
        if page.expert_words > 0 then expert_all[#expert_all + 1] = page.expert_words end
        if name ~= "glossary" and name ~= "bibliography" then
            add_page(substantive, page, orphan)
            if page.expert_words > 0 then expert_sub[#expert_sub + 1] = page.expert_words end
        end
    end
    table.sort(orphan_paths)

    local sections = json.array()
    local names = {}
    for name in pairs(by_section) do names[#names + 1] = name end
    table.sort(names)
    for i = 1, #names do
        local row = { name = names[i] }
        for k, v in pairs(by_section[names[i]]) do row[k] = v end
        sections[#sections + 1] = row
    end
    totals.median_expert_words = median(expert_all)
    totals.median_expert_words_substantive = median(expert_sub)
    totals.substantive_pages = substantive.pages
    totals.substantive_words = substantive.words
    return { version = 1, totals = totals, sections = sections, orphan_paths = orphan_paths }
end

function M.load_documents(knowledge, entries)
    local out = {}
    for i = 1, #entries do
        local p = entries[i].path
        out[p] = M.LearningHTML(posix.read_file(posix.join(knowledge, p)) or "")
    end
    return out
end

-- The phrases learning_metadata looks for in a novice or learner section.
M.ANATOMY_PHRASES = { "goal:", "worked example", "try it", "if it goes wrong" }

-- The phrases found in a section, one per line: all that the anatomy check
-- needs of its text, so the page cache need not hold the text itself.
function M.section_phrases(text)
    local lowered, found = text:lower(), {}
    for i = 1, #M.ANATOMY_PHRASES do
        if lowered:find(M.ANATOMY_PHRASES[i], 1, true) then found[#found + 1] = M.ANATOMY_PHRASES[i] end
    end
    return table.concat(found, "\n")
end

function M.learning_metadata(knowledge, entries, errors, warnings, parsed)
    local reg_path = posix.join(knowledge, "skills/skills.json")
    if not posix.is_file(reg_path) then
        reg_path = posix.join(knowledge, "learn/skills/skills.json")
    end
    local cells = json.array()
    local enforce_tracks = json.array()
    if posix.is_file(reg_path) then
        local ok, err = pcall(function()
            local reg = json.decode(posix.read_file(reg_path))
            if type(reg) ~= "table" or reg.version ~= 1 or not json.is_array(reg.cells) then
                error("expected version 1 and a cells list", 0)
            end
            cells = reg.cells
            enforce_tracks = reg.enforce_tracks or json.array()
            if not json.is_array(enforce_tracks) then
                error("enforce_tracks must list unique known tracks", 0)
            end
            local seen_et = {}
            for i = 1, #enforce_tracks do
                local tr = enforce_tracks[i]
                if type(tr) ~= "string" or not M.TRACK_SET[tr] or seen_et[tr] then
                    error("enforce_tracks must list unique known tracks", 0)
                end
                seen_et[tr] = true
            end
            local seen = {}
            for i = 1, #cells do
                local c = cells[i]
                if type(c) ~= "table"
                        or type(c.id) ~= "string" or trim(c.id) == ""
                        or type(c.domain) ~= "string" or trim(c.domain) == ""
                        or type(c.level) ~= "string" or trim(c.level) == ""
                        or type(c.can_do) ~= "string" or trim(c.can_do) == ""
                        or not M.LEVEL_SET[c.level]
                        or c.id ~= c.domain .. "." .. c.level
                        or not SKILL_ID_RE:fullmatch(c.id)
                        or seen[c.id] then
                    error("invalid or duplicate skill cell", 0)
                end
                seen[c.id] = true
            end
        end)
        if not ok then
            errors[#errors + 1] = "learn/skills/skills.json: " .. tostring(err)
            cells = json.array()
            enforce_tracks = json.array()
        end
    end

    local known = {}
    for i = 1, #cells do known[cells[i].id] = cells[i] end
    if not parsed then
        parsed = M.load_documents(knowledge, entries)
    end

    local bibliography = {}
    local parsed_paths = {}
    for p in pairs(parsed) do parsed_paths[#parsed_paths + 1] = p end
    table.sort(parsed_paths)
    for i = 1, #parsed_paths do
        local p = parsed_paths[i]
        if starts_with(p, "bibliography/") or starts_with(p, "learn/bibliography/") then
            local ref_ids = parsed[p].reference_ids or {}
            for j = 1, #ref_ids do
                local ref = ref_ids[j]
                if not BIB_ID_RE:fullmatch(ref) or bibliography[ref] then
                    errors[#errors + 1] = p .. ": invalid or duplicate bibliography ID " .. py_repr(ref)
                end
                bibliography[ref] = p
            end
        end
    end

    local root = posix.dirname(knowledge)
    local coverage_warnings = json.array()
    local SKIP_ANATOMY = { glossary = true, reference = true, hub = true, path = true, bibliography = true }
    for i = 1, #entries do
        local entry = entries[i]
        local p, kind = entry.path, entry.kind
        if kind ~= "" and not M.KINDS[kind] then
            errors[#errors + 1] = p .. ": unknown kind " .. py_repr(kind)
        end
        local seen_sk = {}
        local dup_sk = false
        for j = 1, #entry.skills do
            local sk = entry.skills[j]
            if not known[sk] then
                report(errors, warnings, root, p, "skill_ids", "unknown skill ID " .. py_repr(sk))
            end
            if seen_sk[sk] then dup_sk = true end
            seen_sk[sk] = true
        end
        if dup_sk then errors[#errors + 1] = p .. ": duplicate skill IDs" end

        local doc = parsed[p]
        for j = 1, #doc.refs do
            local node = doc.refs[j]
            local links = node.links or {}
            if node.tag == "dfn" then
                local g_links = {}
                for k = 1, #links do
                    local base = links[k]:gsub("%?.*$", ""):gsub("#.*$", "")
                    if starts_with(base, "glossary/") or starts_with(base, "learn/glossary/") then
                        g_links[#g_links + 1] = links[k]
                    end
                end
                if #g_links == 0 then
                    -- A glossary page defines its own term: the dfn is the
                    -- definition, not a reference elsewhere, so it links
                    -- nowhere (a page never links to itself).
                    local is_glossary_page = starts_with(p, "glossary/") or
                        starts_with(p, "learn/glossary/")
                    if not is_glossary_page then
                        report(errors, warnings, root, p, "glossary_links", "dfn requires a glossary link")
                    end
                end
                for k = 1, #g_links do
                    local lnk = g_links[k]
                    local hash_pos = lnk:find("#", 1, true)
                    local target = (hash_pos and lnk:sub(1, hash_pos - 1) or lnk):gsub("%?.*$", "")
                    local frag = hash_pos and lnk:sub(hash_pos + 1) or ""
                    if not parsed[target] then
                        errors[#errors + 1] = p .. ": missing glossary target " .. py_repr(lnk)
                    elseif frag ~= "" then
                        errors[#errors + 1] = p .. ": cross-page glossary fragments are unsupported; link to a term page"
                    end
                end
            else
                local ref = (node.attrs and node.attrs["data-ref"]) or ""
                if not bibliography[ref] then
                    errors[#errors + 1] = p .. ": unknown bibliography ID " .. py_repr(ref)
                elseif not has_val(links, bibliography[ref]) then
                    errors[#errors + 1] = p .. ": cite " .. py_repr(ref) .. " requires its bibliography link"
                end
            end
        end

        if not SKIP_ANATOMY[kind] then
            for j = 1, #doc.sections do
                local sec = doc.sections[j]
                local lvl = sec.attrs["data-level"]
                if lvl == "novice" or lvl == "learner" then
                    local txt = sec.phrases or M.section_phrases(table.concat(sec.text, " "))
                    if lvl == "novice" then
                        local forbidden = json.array()
                        if txt:find("goal:", 1, true) then forbidden[#forbidden + 1] = "goal:" end
                        if txt:find("try it", 1, true) then forbidden[#forbidden + 1] = "try it" end
                        if sec.quiz then forbidden[#forbidden + 1] = "quiz" end
                        if #forbidden > 0 then
                            local msg = p .. ": novice anatomy: forbidden " .. table.concat(forbidden, ", ")
                            if M.D221_PILOT_PAGES[p] then
                                errors[#errors + 1] = msg
                            else
                                coverage_warnings[#coverage_warnings + 1] = { path = p, level = lvl, forbidden = forbidden }
                            end
                        end
                    elseif lvl == "learner" then
                        local req = { "goal:" }
                        -- A page that only explains a concept does not teach a
                        -- command and needs no interactive sandbox. Command
                        -- practice pages (tutorial and how-to) still do.
                        if kind ~= "explanation" and not sec["sandbox-example"] then
                            req[#req + 1] = "worked example"
                        end
                        req[#req + 1] = "try it"
                        req[#req + 1] = "if it goes wrong"
                        local missing = json.array()
                        for k = 1, #req do
                            if not txt:find(req[k], 1, true) then missing[#missing + 1] = req[k] end
                        end
                        if not sec.quiz then missing[#missing + 1] = "quiz" end
                        if #missing > 0 then
                            local msg = p .. ": learner anatomy: missing " .. table.concat(missing, ", ")
                            if M.D221_PILOT_PAGES[p] then
                                errors[#errors + 1] = msg
                            else
                                coverage_warnings[#coverage_warnings + 1] = { path = p, level = lvl, missing = missing }
                            end
                        end
                    end
                end
            end
        end
    end

    local coverage = json.array()
    for i = 1, #cells do
        local cell = cells[i]
        local pages_list, paths_list = json.array(), json.array()
        for j = 1, #entries do
            local e = entries[j]
            if has_val(e.skills, cell.id) then
                if e.kind == "path" then paths_list[#paths_list + 1] = e.path
                else pages_list[#pages_list + 1] = e.path end
            end
        end
        table.sort(pages_list)
        table.sort(paths_list)
        local row = {}
        for k, v in pairs(cell) do row[k] = v end
        row.pages = pages_list
        row.paths = paths_list
        row.page_gap = #pages_list == 0
        row.path_gap = #paths_list == 0
        coverage[#coverage + 1] = row
    end

    local unclassified, unmapped = json.array(), json.array()
    for i = 1, #entries do
        if entries[i].kind == "" then unclassified[#unclassified + 1] = entries[i].path end
        if #entries[i].skills == 0 then unmapped[#unmapped + 1] = entries[i].path end
    end
    table.sort(unclassified)
    table.sort(unmapped)
    return {
        version = 1,
        enforced_tracks = enforce_tracks,
        cells = coverage,
        warnings = coverage_warnings,
        unclassified_pages = unclassified,
        unmapped_pages = unmapped,
    }
end

function M.normalize_search_meta(entries, errors)
    for i = 1, #entries do
        local entry = entries[i]
        for _, field in ipairs({ "search_boost", "search_exclude" }) do
            local norm = json.array()
            local seen = {}
            for _, authored in ipairs(entry[field] or {}) do
                local tok = search_tokens.single_token(authored)
                if not tok or search_tokens.STOP_WORDS[tok.raw:lower()] then
                    errors[#errors + 1] = entry.path .. ": " .. field .. " entry " .. py_repr(authored) ..
                        " is not a single search term"
                elseif seen[tok.stem] then
                    errors[#errors + 1] = entry.path .. ": duplicate " .. field .. " term " .. py_repr(authored)
                else
                    seen[tok.stem] = true
                    norm[#norm + 1] = tok
                end
            end
            entry[field] = norm
        end
        local bset = {}
        for _, t in ipairs(entry.search_boost) do bset[t.stem] = true end
        local overlap = {}
        for _, t in ipairs(entry.search_exclude) do
            if bset[t.stem] then overlap[#overlap + 1] = t.stem end
        end
        table.sort(overlap)
        for _, stem in ipairs(overlap) do
            errors[#errors + 1] = entry.path .. ": search term " .. py_repr(stem) .. " is both boosted and excluded"
        end
    end
end

function M.anchor_rows(doc)
    local rows = json.array()
    local seen = {}
    local cands = {}
    for i = 1, #doc.anchors do cands[#cands + 1] = doc.anchors[i] end
    for i = 1, #doc.heading_texts do
        cands[#cands + 1] = { name = doc.heading_texts[i], source = "heading" }
    end
    for i = 1, #cands do
        local name = trim(cands[i].name)
        if name ~= "" then
            local key = name:lower() .. "\0" .. cands[i].source
            if not seen[key] then
                seen[key] = true
                rows[#rows + 1] = { name = name, source = cands[i].source }
            end
        end
    end
    table.sort(rows, function(a, b)
        local la, lb = a.name:lower(), b.name:lower()
        if la ~= lb then return la < lb end
        return a.source < b.source
    end)
    return rows
end

function M.derive_search_terms(entry, doc, include_boost)
    if include_boost == nil then include_boost = true end
    local terms = {}
    local function add_text(text, source)
        for _, tok in ipairs(search_tokens.tokenize(text or "")) do
            local stem = tok.stem
            local cur = terms[stem]
            if source == "text" then
                if not cur then
                    terms[stem] = { term = tok.raw, stem = stem, weight = M.SEARCH_WEIGHTS.text, source = "text" }
                elseif cur.source == "text" then
                    cur.weight = math.min(cur.weight + M.SEARCH_WEIGHTS.text, M.SEARCH_TEXT_WEIGHT_CAP)
                end
            else
                if not cur or M.SEARCH_WEIGHTS[source] > cur.weight then
                    terms[stem] = { term = tok.raw, stem = stem, weight = M.SEARCH_WEIGHTS[source], source = source }
                end
            end
        end
    end
    add_text(entry.topic, "topic")
    add_text(entry.title, "title")
    add_text(entry.summary, "summary")
    for i = 1, #entry.keywords do add_text(entry.keywords[i], "keyword") end
    add_text(doc.search_text, "text")
    if include_boost then
        for i = 1, #entry.search_boost do
            local tok = entry.search_boost[i]
            local cur = terms[tok.stem]
            local w = M.SEARCH_WEIGHTS.boost + (cur and cur.weight or 0)
            terms[tok.stem] = { term = tok.raw, stem = tok.stem, weight = w, source = "boost" }
        end
    end
    return terms
end

-- A document with a `search` field was prepared before from the same page;
-- otherwise the result is left there for the page cache.
function M.prepare_search(entries, documents, errors, warnings)
    M.normalize_search_meta(entries, errors)
    for i = 1, #entries do
        local entry = entries[i]
        local doc = documents[entry.path]
        if doc.search then
            entry.search = doc.search
            goto continue
        end
        local avail = M.derive_search_terms(entry, doc, false)
        for _, field in ipairs({ "search_boost", "search_exclude" }) do
            for _, tok in ipairs(entry[field]) do
                if not avail[tok.stem] then
                    errors[#errors + 1] = entry.path .. ": " .. field .. " term " .. py_repr(tok.raw) ..
                        " does not appear on the page"
                end
            end
        end
        local terms = M.derive_search_terms(entry, doc, true)
        for _, tok in ipairs(entry.search_exclude) do
            terms[tok.stem] = nil
        end
        if #entry.search_exclude > 0 and next(terms) == nil then
            errors[#errors + 1] = entry.path .. ": search-exclude removes every search term"
        end
        local rows = json.array()
        for _, row in pairs(terms) do rows[#rows + 1] = row end
        table.sort(rows, function(a, b)
            if a.weight ~= b.weight then return a.weight > b.weight end
            if a.term ~= b.term then return a.term < b.term end
            return a.stem < b.stem
        end)
        local top = json.array()
        for j = 1, math.min(#rows, M.SEARCH_TERMS_MAX) do top[j] = rows[j] end
        local boost_raw, excl_raw = json.array(), json.array()
        for j = 1, #entry.search_boost do boost_raw[j] = entry.search_boost[j].raw end
        for j = 1, #entry.search_exclude do excl_raw[j] = entry.search_exclude[j].raw end
        entry.search = {
            boost = boost_raw,
            exclude = excl_raw,
            terms = top,
            anchors = M.anchor_rows(doc),
        }
        doc.search = entry.search
        ::continue::
    end
end

function M.validate_path_presentation(entries, errors, warnings, version)
    if not ver_ge(version or "0.0.0", 0, 139) then return end
    local seen = {}
    for i = 1, #entries do
        local entry = entries[i]
        if entry.kind == "path" then
            local rel = entry.path
            local cat = entry.path_category or ""
            local ord = tostring(entry.path_order or "")
            if not M.PATH_CATEGORY_RANK[cat] then
                errors[#errors + 1] = rel .. ": unknown path category " .. py_repr(cat) ..
                    " (expected " .. table.concat(M.PATH_CATEGORIES, ", ") .. ")"
            end
            if not ord:match("^%d+$") or tonumber(ord) < 1 then
                errors[#errors + 1] = rel .. ": path order must be a positive integer"
            else
                local key = cat .. "/" .. tostring(tonumber(ord))
                if seen[key] then
                    errors[#errors + 1] = string.format(
                        "%s: duplicate path presentation order %s/%s (already used by %s)",
                        rel, cat, ord, seen[key])
                else
                    seen[key] = rel
                end
            end
        end
    end
end

function M.validate_global_entries(entries, errors, warnings)
    local volume1_standalone = false
    for i = 1, #entries do
        if entries[i].path == "index.html" and entries[i].topic == "volume1-index" then
            volume1_standalone = true
            break
        end
    end
    local seen_topics = {}
    local by_topic = {}
    for i = 1, #entries do
        local e = entries[i]
        if seen_topics[e.topic] then
            errors[#errors + 1] = string.format("%s: duplicate topic %s (already used by %s)",
                e.path, py_repr(e.topic), seen_topics[e.topic])
        else
            seen_topics[e.topic] = e.path
        end
        by_topic[e.topic] = e
    end
    for i = 1, #entries do
        local e = entries[i]
        for j = 1, #e.prereqs do
            local p = e.prereqs[j]
            if not seen_topics[p] and not volume1_standalone then
                errors[#errors + 1] = e.path .. ": prerequisite " .. py_repr(p) .. " is not a topic"
            end
        end
    end

    local done, visiting = {}, {}
    local function visit(topic)
        if visiting[topic] then
            errors[#errors + 1] = by_topic[topic].path .. ": prerequisite cycle at " .. py_repr(topic)
            return
        end
        if done[topic] or not by_topic[topic] then return end
        visiting[topic] = true
        for _, pr in ipairs(by_topic[topic].prereqs) do visit(pr) end
        visiting[topic] = nil
        done[topic] = true
    end
    for i = 1, #entries do visit(entries[i].topic) end

    local path_defs = {}
    for i = 1, #entries do
        if entries[i].kind == "path" then path_defs[entries[i].topic] = entries[i] end
    end
    local seen_steps = {}
    local steps_by_pid = {}
    for i = 1, #entries do
        local e = entries[i]
        for _, ref in ipairs(e.paths or {}) do
            local pid, step = ref.id, ref.step
            if not path_defs[pid] then
                errors[#errors + 1] = e.path .. ": unknown learning path " .. py_repr(pid)
            else
                local key = pid .. ":" .. tostring(step)
                if seen_steps[key] then
                    errors[#errors + 1] = string.format("%s: duplicate step %d on path %s (already used by %s)",
                        e.path, step, py_repr(pid), seen_steps[key])
                else
                    seen_steps[key] = e.path
                    steps_by_pid[pid] = steps_by_pid[pid] or {}
                    steps_by_pid[pid][#steps_by_pid[pid] + 1] = step
                end
            end
        end
    end

    if not volume1_standalone then
        for pid, pdef in pairs(path_defs) do
            local st = steps_by_pid[pid] or {}
            table.sort(st)
            local ok = true
            for i = 1, #st do if st[i] ~= i then ok = false; break end end
            if not ok then
                local s = {}
                for i = 1, #st do s[i] = tostring(st[i]) end
                errors[#errors + 1] = string.format("%s: path %s steps [%s] are not contiguous from 1",
                    pdef.path, py_repr(pid), table.concat(s, ", "))
            end
        end
    end
end

function M.validate_path_pages(knowledge, entries, errors, warnings, version, texts)
    if not ver_ge(version or "0.0.0", 0, 82) then return end
    local root = posix.dirname(knowledge)
    local volume1_standalone = load_volume0_pages(knowledge) ~= nil
    for i = 1, #entries do
        local entry = entries[i]
        if entry.kind == "path" then
            local rel = entry.path
            local text = texts and texts[rel] or nil
            if text == nil then
                local p = posix.join(knowledge, rel)
                if posix.is_file(p) then text = posix.read_file(p) end
            end
            if text then
                local headings = {}
                for m in PATH_H2_RE:finditer(text) do
                    local s, e = m:span(0)
                    headings[#headings + 1] = { s, e + 1, strip_tags(m:group(1)) }
                end
                local stages = {}
                for idx = 1, #headings do
                    local _, after_end, label = headings[idx][1], headings[idx][2], headings[idx][3]
                    local sm = PATH_STAGE_RE:match(label)
                    if sm then
                        local stop = headings[idx + 1] and (headings[idx + 1][1] - 1) or #text
                        local num = tonumber(sm:group(2) or sm:group(3))
                        stages[#stages + 1] = { num, label, text:sub(after_end, stop) }
                    end
                end
                if #stages < 3 or #stages > 6 then
                    errors[#errors + 1] = string.format("%s: path needs three to six stages, found %d", rel, #stages)
                end
                local nums_ok = true
                local num_strs = {}
                for j = 1, #stages do
                    num_strs[j] = tostring(stages[j][1])
                    if stages[j][1] ~= j then nums_ok = false end
                end
                if not nums_ok then
                    errors[#errors + 1] = string.format("%s: path stages [%s] are not numbered from 1",
                        rel, table.concat(num_strs, ", "))
                end
                for j = 1, #stages do
                    local num, _, body = stages[j][1], stages[j][2], stages[j][3]
                    local steps = {}
                    for lm in PATH_HREF_RE:finditer(body) do
                        local link = lm:group(1)
                        local qpos = link:find("?", 1, true)
                        local target = qpos and link:sub(1, qpos - 1) or link
                        local query = qpos and link:sub(qpos + 1) or ""
                        if not starts_with_any(target, { "http://", "https://", "mailto:", "man:", "tam:", "#" })
                                and not starts_with_any(target, PATH_NON_PAGES)
                                and target ~= "index.html" then
                            if not PATH_LEVEL_RE:fullmatch(query) then
                                errors[#errors + 1] = string.format("%s: stage %d link %s needs a ?level=0-3 lens",
                                    rel, num, py_repr(link))
                            else
                                local tfile = target:gsub("#.*$", "")
                                if not posix.is_file(posix.join(knowledge, tfile)) then
                                    errors[#errors + 1] = string.format("%s: stage %d step %s does not name an existing page",
                                        rel, num, py_repr(tfile))
                                else
                                    steps[#steps + 1] = tfile
                                end
                            end
                        end
                    end
                    local min_steps = volume1_standalone and 0 or 1
                    if #steps < min_steps or #steps > 4 then
                        errors[#errors + 1] = string.format("%s: stage %d needs one to four page steps, found %d",
                            rel, num, #steps)
                    end
                    local quizzes = {}
                    for dm in PATH_DETAILS_RE:finditer(body) do
                        if has_val(class_tokens(dm:group(1)), "q") then
                            quizzes[#quizzes + 1] = dm:group(2)
                        end
                    end
                    if #quizzes == 0 then
                        report(errors, warnings, root, rel, "checkpoint_quiz", string.format("%s: stage %d needs a checkpoint quiz", rel, num))
                    end
                    for _, block in ipairs(quizzes) do
                        local sm = SUMMARY_TAG_RE:search(block)
                        if not sm or strip_tags(sm:group(1)) == "" then
                            report(errors, warnings, root, rel, "checkpoint_quiz", string.format("%s: stage %d quiz needs a question summary", rel, num))
                        end
                        local ans = SUMMARY_TAG_RE:sub("", block, 1)
                        if strip_tags(ans) == "" then
                            report(errors, warnings, root, rel, "checkpoint_quiz", string.format("%s: stage %d quiz needs an answer", rel, num))
                        end
                    end
                end

                local capstones = {}
                for idx = 1, #headings do
                    if starts_with(headings[idx][3]:lower(), "capstone") then
                        capstones[#capstones + 1] = idx
                    end
                end
                if #capstones ~= 1 then
                    errors[#errors + 1] = string.format("%s: path needs exactly one capstone heading, found %d",
                        rel, #capstones)
                else
                    local idx = capstones[1]
                    local stop = headings[idx + 1] and (headings[idx + 1][1] - 1) or #text
                    local body = text:sub(headings[idx][2], stop)
                    local sols = {}
                    for dm in PATH_DETAILS_RE:finditer(body) do
                        if has_val(class_tokens(dm:group(1)), "solution") then
                            sols[#sols + 1] = dm:group(2)
                        end
                    end
                    if #sols ~= 1 then
                        errors[#errors + 1] = string.format("%s: capstone needs exactly one folded solution, found %d",
                            rel, #sols)
                    elseif strip_tags(sols[1]) == "" then
                        errors[#errors + 1] = rel .. ": capstone solution is empty"
                    end
                end

                local nexts = {}
                for idx = 1, #headings do
                    if starts_with(headings[idx][3]:lower(), "next path") then
                        nexts[#nexts + 1] = idx
                    end
                end
                if #nexts ~= 1 then
                    errors[#errors + 1] = string.format("%s: path needs one Next paths heading, found %d", rel, #nexts)
                else
                    local idx = nexts[1]
                    local stop = headings[idx + 1] and (headings[idx + 1][1] - 1) or #text
                    local body = text:sub(headings[idx][2], stop)
                    local has_int = false
                    for lm in PATH_HREF_RE:finditer(body) do
                        if not starts_with_any(lm:group(1), { "http://", "https://", "mailto:", "man:", "tam:" }) then
                            has_int = true; break
                        end
                    end
                    if not has_int then
                        report(errors, warnings, root, rel, "next_paths", "Next paths needs at least one internal link")
                    end
                end

                local opening = headings[1] and text:sub(1, headings[1][1] - 1) or text
                for _, label in ipairs({ "Outcome", "Prerequisites", "Time" }) do
                    local fm = path_field_re(label):search(opening)
                    if not fm or strip_tags(fm:group(1)) == "" then
                        report(errors, warnings, root, rel, "opening_fields", "path opening needs a " .. label:lower() .. " line")
                    end
                end
                local pm = path_field_re("Prerequisites"):search(opening)
                if pm then
                    for lm in PATH_HREF_RE:finditer(pm:group(1)) do
                        local lnk = lm:group(1)
                        local target = lnk:gsub("#.*$", ""):gsub("%?.*$", "")
                        if target ~= "" and not posix.is_file(posix.join(knowledge, target)) then
                            errors[#errors + 1] = rel .. ": prerequisite link " .. py_repr(lnk) ..
                                " does not name an existing page"
                        end
                    end
                end
                local tm = TIME_RE:search(opening)
                if tm and PATH_TIME_BY_STAGES[#stages] then
                    local exp = PATH_TIME_BY_STAGES[#stages]
                    if tonumber(tm:group(1)) ~= exp then
                        errors[#errors + 1] = string.format("%s: time should be about %d minutes for %d stages",
                            rel, exp, #stages)
                    end
                end
                local am = ASIDE_RE:search(opening)
                if not am or not has_val(class_tokens(am:group(1)), "note") or not STUCK_RE:search(am:group(2)) then
                    report(errors, warnings, root, rel, "stuck_note", "path opening needs an If you're stuck note")
                else
                    for _, pair in ipairs({
                        { "tam man", "manuals" }, { "tam help", "built-in help" },
                        { "tam search", "search" }, { "help/manuals.html", "manuals page" },
                    }) do
                        if not am:group(2):find(pair[1], 1, true) then
                            report(errors, warnings, root, rel, "failure_branch", "failure branch needs " .. pair[2])
                        end
                    end
                end
                local cp_num = 0
                for dm in PATH_DETAILS_RE:finditer(text) do
                    if has_val(class_tokens(dm:group(1)), "q") then
                        cp_num = cp_num + 1
                        local ans = SUMMARY_TAG_RE:sub("", dm:group(2), 1)
                        local sm = PATH_STATE_RE:search(ans)
                        if not sm or strip_tags(sm:group(1)) == "" then
                            report(errors, warnings, root, rel, "checkpoints", string.format("%s: checkpoint %d needs an expected sandbox state",
                                rel, cp_num))
                        end
                    end
                end
            end
        end
    end
end

function M.index_outputs(entries, coverage, metrics)
    table.sort(entries, function(a, b) return a.topic < b.topic end)

    local rows = { "topic\tpath\ttitle\tsummary\tkeywords\ttrack\tprereqs\trev\tupdated\n" }
    local parents = { "path\tparent\n" }
    local kinds = { "path\tkind\n" }
    local skills = { "path\tskills\n" }
    local path_defs, path_steps = {}, {}

    for i = 1, #entries do
        local e = entries[i]
        local kws = table.concat(e.keywords, ", ")
        local prs = table.concat(e.prereqs, ", ")
        local par = (e.parent ~= json.null and e.parent) or ""
        rows[#rows + 1] = string.format("%s\t%s\t%s\t%s\t%s\t%s\t%s\t%d\t%s\n",
            e.topic, e.path, e.title, e.summary, kws, e.track, prs, e.rev, e.updated)
        parents[#parents + 1] = string.format("%s\t%s\n", e.path, par)
        if e.kind ~= "" then kinds[#kinds + 1] = string.format("%s\t%s\n", e.path, e.kind) end
        if #e.skills > 0 then skills[#skills + 1] = string.format("%s\t%s\n", e.path, table.concat(e.skills, ",")) end
        if e.kind == "path" then path_defs[e.topic] = e end
        for _, ref in ipairs(e.paths or {}) do
            path_steps[ref.id] = path_steps[ref.id] or {}
            path_steps[ref.id][#path_steps[ref.id] + 1] = { ref.step, e.path, e.title }
        end
    end

    local search = { "path\tterm\tstem\tweight\tsource\n" }
    local anchors = { "path\tname\tsource\n" }
    for i = 1, #entries do
        local e = entries[i]
        for _, term in ipairs(e.search.terms) do
            search[#search + 1] = string.format("%s\t%s\t%s\t%d\t%s\n",
                e.path, clean_tsv(term.term), clean_tsv(term.stem), term.weight, term.source)
        end
        for _, tok in ipairs(e.search_exclude) do
            search[#search + 1] = string.format("%s\t%s\t%s\t0\texclude\n",
                e.path, clean_tsv(tok.raw), clean_tsv(tok.stem))
        end
        for _, anc in ipairs(e.search.anchors) do
            anchors[#anchors + 1] = string.format("%s\t%s\t%s\n",
                e.path, clean_tsv(anc.name), anc.source)
        end
    end

    local pids = {}
    for pid in pairs(path_defs) do pids[#pids + 1] = pid end
    table.sort(pids, function(a, b)
        local pa, pb = path_defs[a], path_defs[b]
        local ra = M.PATH_CATEGORY_RANK[pa.path_category or ""] or (#M.PATH_CATEGORIES + 1)
        local rb = M.PATH_CATEGORY_RANK[pb.path_category or ""] or (#M.PATH_CATEGORIES + 1)
        if ra ~= rb then return ra < rb end
        local oa = tonumber(pa.path_order) or 0
        local ob = tonumber(pb.path_order) or 0
        if oa ~= ob then return oa < ob end
        return a < b
    end)

    local paths_tsv = { "record\tpath_id\targ1\targ2\targ3\targ4\tcategory\torder\toutcome\tprerequisites\ttime\n" }
    for i = 1, #pids do
        local pid = pids[i]
        local pdef = path_defs[pid]
        paths_tsv[#paths_tsv + 1] = string.format("P\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n",
            clean_tsv(pid), clean_tsv(pdef.title), clean_tsv(pdef.path), clean_tsv(pdef.summary),
            table.concat(pdef.skills, ","),
            clean_tsv(pdef.path_category), clean_tsv(pdef.path_order),
            clean_tsv(pdef.path_outcome), clean_tsv(pdef.path_prerequisites), clean_tsv(pdef.path_time))
        local st = path_steps[pid] or {}
        table.sort(st, function(x, y)
            if x[1] ~= y[1] then return x[1] < y[1] end
            return x[2] < y[2]
        end)
        for j = 1, #st do
            paths_tsv[#paths_tsv + 1] = string.format("S\t%s\t%d\t%s\t%s\t\n",
                clean_tsv(pid), st[j][1], clean_tsv(st[j][2]), clean_tsv(st[j][3]))
        end
    end

    local outputs = {
        ["index.tsv"] = table.concat(rows),
        ["index.parents.tsv"] = table.concat(parents),
        ["index.kinds.tsv"] = table.concat(kinds),
        ["index.skills.tsv"] = table.concat(skills),
        ["index.paths.tsv"] = table.concat(paths_tsv),
        ["index.search.tsv"] = table.concat(search),
        ["index.anchors.tsv"] = table.concat(anchors),
        ["coverage.json"] = json.encode(coverage, { indent = 2, sort_keys = true }) .. "\n",
        ["index.json"] = json.encode(entries, { indent = 2, sort_keys = true }) .. "\n",
    }
    if metrics then
        outputs["metrics.json"] = json.encode(metrics, { indent = 2, sort_keys = true }) .. "\n"
    end
    return outputs
end

function M.reference_main(root)
    root = root and (posix.realpath(root) or posix.abspath(root)) or posix.dirname(posix.abspath(script_dir))
    local knowledge_dir = posix.join(root, "knowledge")
    if not posix.is_dir(knowledge_dir) then
        io.stderr:write("Error: knowledge directory not found at " .. knowledge_dir .. "\n")
        return 1
    end
    local errors = {}
    local warnings = {}
    local entries = json.array()
    local git_cache = M.load_all_git_page_revisions(root)
    local files = posix.walk_files(knowledge_dir)
    for i = 1, #files do
        if files[i].rel:sub(-5) == ".html" then
            entries[#entries + 1] = M.parse_page(root, files[i].path, files[i].rel, errors, git_cache)
        end
    end
    M.validate_global_entries(entries, errors, warnings)

    local vpath = posix.join(knowledge_dir, "version")
    local version = "0.0.0"
    if not posix.is_file(vpath) then
        errors[#errors + 1] = "knowledge/version: missing version file"
    else
        version = trim(posix.read_file(vpath))
        if not version:match("^%d+%.%d+%.%d+") then
            errors[#errors + 1] = "knowledge/version: invalid version " .. py_repr(version) .. " (expected X.Y.Z)"
        end
    end

    M.check_hierarchy(knowledge_dir, entries, version, errors, warnings)
    local documents = M.load_documents(knowledge_dir, entries)
    local coverage = M.learning_metadata(knowledge_dir, entries, errors, warnings, documents)
    M.prepare_search(entries, documents, errors, warnings)
    M.validate_path_pages(knowledge_dir, entries, errors, warnings, version)
    M.validate_path_presentation(entries, errors, warnings, version)

    if #errors > 0 then
        for i = 1, #errors do io.stderr:write("Error: " .. errors[i] .. "\n") end
        return 1
    end
    if #warnings > 0 then
        for i = 1, #warnings do io.stdout:write("Warning: " .. warnings[i] .. "\n") end
    end

    local metric_pages = json.array()
    for i = 1, #entries do
        metric_pages[#metric_pages + 1] = M.metric_page(entries[i].path, entries[i].kind, documents[entries[i].path])
    end
    local outputs = M.index_outputs(entries, coverage, M.page_metrics(metric_pages))
    for name, content in pairs(outputs) do
        M.write_if_changed(posix.join(knowledge_dir, name), content)
    end

    local tldr_dir = posix.join(knowledge_dir, "tldr")
    if posix.is_dir(posix.join(tldr_dir, "pages")) then
        local tldr_script = posix.join(script_dir, "build-tldr-index.lua")
        if posix.is_file(tldr_script) then
            local mod = dofile(tldr_script)
            if mod and mod.build_tldr_index then mod.build_tldr_index(tldr_dir) end
        end
    end

    if posix.exists(posix.join(root, ".git")) then
        local r = proc.run({ "git", "-C", root, "log", "-n", "1", "--format=%h", "--", "knowledge", "tools" }, { capture = true })
        local cid = r.code == 0 and trim(r.stdout) or ""
        if cid ~= "" then
            local st = proc.run({ "git", "-C", root, "status", "--porcelain", "--", "knowledge", "tools" }, { capture = true })
            if trim(st.stdout) ~= "" then cid = cid .. "-dirty" end
            M.write_if_changed(posix.join(knowledge_dir, ".build_id"), cid .. "\n")
        end
    end

    io.stdout:write(string.format("Generated index.tsv and its companion outputs with %d entries.\n", #entries))
    if #coverage.warnings > 0 then
        io.stdout:write(string.format("Learning warnings: %d level sections need migration; see coverage.json.\n",
            #coverage.warnings))
    end
    return 0
end

function M.main(root)
    local pipe_path = posix.join(script_dir, "corpus_pipeline.lua")
    if not posix.is_file(pipe_path) then
        return M.reference_main(root)
    end
    local pipeline = dofile(pipe_path)
    return pipeline.run(root, "index")
end

if debug.getinfo(3) == nil and arg and arg[0] and arg[0]:match("[^/]+$") == "build-index.lua" then
    local opts = cli.parse(arg, { options = { root = true } })
    os.exit(M.main(opts.root))
end

return M
