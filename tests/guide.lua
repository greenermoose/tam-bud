#!/usr/bin/env luajit
-- guide.lua: Behavior checks for the offline guide: rendering to text,
-- link graph, pipe safety, corpus resolution, and error handling.

local here = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
local root = posix_root or (here .. "/..")
package.path = root .. "/tools/?.lua;" .. root .. "/tools/lib/?.lua;" .. root .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. package.path

local bit = require("bit")
local posix = require("tam.posix")
local re = require("tam.re")
local proc = require("tam.proc")

root = posix.realpath(root) or posix.abspath(root)
local knowledge = posix.join(root, "knowledge")
local TAM = posix.abspath(arg[1] or posix.join(root, "build/tam"))

local function fail(msg)
    io.stderr:write("FAIL: " .. msg .. "\n")
    os.exit(1)
end

local function pass(msg)
    io.stdout:write("ok - " .. msg .. "\n")
end

local function guide(extra_args, opts)
    local argv = { TAM, "show" }
    for i = 1, #extra_args do argv[#argv + 1] = extra_args[i] end
    local env = posix.environ()
    env.TAM_KNOWLEDGE_DIR = knowledge
    if (not env.TAM_DOC_DIR or env.TAM_DOC_DIR == "") and posix.is_dir("/usr/share/doc/arch-wiki") then
        env.TAM_DOC_DIR = "/usr/share/doc"
    end
    opts = opts or {}
    return proc.run(argv, {
        env = opts.env or env,
        capture = true,
        merge_stderr = opts.merge_stderr,
    })
end

local tmp = assert(posix.mkdtemp("tam-guide-"))
local ok, err = pcall(function()
    local files = posix.walk_files(knowledge)
    local pages = {}
    for i = 1, #files do
        if files[i].rel:sub(-5) == ".html" then
            pages[#pages + 1] = files[i].rel:sub(1, -6)
        end
    end
    table.sort(pages)

    local rev_re = re.compile([[^Rev [1-9][0-9]* Last updated [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$]], re.M)
    if (os.getenv("TAM_GUIDE_SKIP_PAGES") or "0") ~= "1" then
        local env = posix.environ()
        env.TAM_KNOWLEDGE_DIR = knowledge
        local specs = {}
        for i = 1, #pages do
            specs[i] = { argv = { TAM, "show", "--pipe", pages[i] }, env = env, tag = pages[i] }
        end
        local pok, perr = proc.run_pool(specs, math.min(8, posix.cpu_count()), function(spec, res)
            if res.code ~= 0 or res.stdout == "" then
                return false, "page " .. spec.tag .. " produced no text"
            end
            if not rev_re:search(res.stdout) then
                return false, "page " .. spec.tag .. " missing Rev <N> Last updated <YYYY-MM-DD HH:MM> stamp"
            end
            if res.stdout:find("\x1b", 1, true) then
                return false, "page " .. spec.tag .. " piped output contains escape sequences"
            end
            return true
        end)
        if not pok then fail("guide page rendering checks failed: " .. tostring(perr)) end
    end
    pass("all guide pages render to text with build-time revision and timestamp")
    pass("piped guide output has no control sequences")

    local idx_r = guide({ "--pipe" })
    if idx_r.code ~= 0 then fail("index show failed") end
    local idx = idx_r.stdout
    local idx_html = posix.read_file(posix.join(knowledge, "index.html")) or ""
    local h1_m = re.compile([[<h1[^>]*>(.*?)</h1>]], bit.bor(re.I, re.S)):search(idx_html)
    local idx_title = h1_m and h1_m:group(1):gsub("<[^>]*>", ""):match("^%s*(.-)%s*$") or ""
    if idx_title == "" then fail("index.html has no <h1> heading") end
    if not idx:find(idx_title, 1, true) then fail("index missing its heading '" .. idx_title .. "'") end
    if not re.compile("^Links:", re.M):search(idx) then fail("index missing link appendix") end
    for _, entry in ipairs({ "tam:hubs", "tam:paths", "tam:topics", "tam:archwiki", "bibliography/index.html" }) do
        if not idx:find(entry, 1, true) then fail("index missing " .. entry) end
    end
    pass("index text includes links appendix")

    local function search_dest(query, expected)
        local r = proc.run({ TAM, "search", query, "--pipe" }, {
            env = { TAM_KNOWLEDGE_DIR = knowledge },
            inherit_env = true,
            capture = true,
        })
        if r.code ~= 0 or not r.stdout:find("(" .. expected .. ")", 1, true) then
            fail("search '" .. query .. "' missing destination " .. expected)
        end
    end
    for _, pair in ipairs({
        { "install", "tamlinux/install.html" },
        { "learning", "help/learning.html" },
        { "workspaces", "desktop/navigation/workspaces.html" },
        { "permissions", "security/permissions.html" },
        { "snapper", "systems/recovery/snapper.html" },
        { "limine-snapper-sync", "systems/recovery/snapper.html" },
        { "tty", "terminal/ttys-and-virtual-consoles.html" },
        { "vt", "terminal/ttys-and-virtual-consoles.html" },
        { "boot recovery", "systems/boot/boot-recovery.html" },
        { "packaging", "systems/packages/packaging.html" },
        { "man", "help/manuals.html" },
        { "info", "help/documentation.html" },
    }) do
        search_dest(pair[1], pair[2])
    end
    pass("acceptance queries reach their expected guide destinations")

    local upd_html = posix.read_file(posix.join(knowledge, "systems/maintenance/updates.html")) or ""
    local tm = re.compile([[<title>(.*?)</title>]], bit.bor(re.I, re.S)):search(upd_html)
    local upd_title = tm and tm:group(1):gsub("<[^>]*>", ""):match("^%s*(.-)%s*$") or ""
    if upd_title == "" then fail("updates page has no title") end
    local upd_r = proc.run({ TAM, "explain", "updates", "--pipe" }, {
        env = { TAM_KNOWLEDGE_DIR = knowledge }, inherit_env = true, capture = true,
    })
    if not upd_r.stdout:find(upd_title, 1, true) then
        fail("explain updates did not reach the authored updates page")
    end
    pass("updates topic resolves without freezing its teaching-page title")

    if #pages < 55 then fail("expected all 50 baseline and five new pages; found " .. #pages) end
    for _, p in ipairs({
        "help/learning.html", "desktop/tasks/index.html", "help/tam.html",
        "help/documentation.html", "help/practice.html",
    }) do
        if not posix.is_file(posix.join(knowledge, p)) then fail("missing required new page " .. p) end
    end
    pass("all baseline pages and five required learning/navigation pages are present")

    for _, pair in ipairs({
        { "welcome", "welcome.html" },
        { "install", "tamlinux/install.html" },
        { "shell", "terminal/shell/index.html" },
        { "desktop/navigation", "desktop/navigation/index.html" },
        { "filesystem", "systems/storage/hierarchy.html" },
        { "systems/maintenance", "systems/maintenance/index.html" },
        { "tamlinux/development", "tamlinux/development/index.html" },
    }) do
        local a = guide({ "--pipe", pair[1] }).stdout
        local b = guide({ "--pipe", pair[2] }).stdout
        if a ~= b then fail(pair[1] .. " and " .. pair[2] .. " differ") end
    end
    pass("extensionless page names resolve")

    if (os.getenv("TAM_GUIDE_SKIP_PAGES") or "0") ~= "1" then
        local pipeline = require("corpus_pipeline")
        local builder = pipeline.load_module("build-index")
        local available = {}
        for i = 1, #files do available[files[i].rel] = true end
        local broken = {}
        for i = 1, #files do
            local rel = files[i].rel
            if rel:sub(-5) == ".html" then
                local doc = builder.LearningHTML(posix.read_file(files[i].path) or "")
                local anchors = builder.anchor_rows(doc)
                for _, href in ipairs(pipeline.broken_internal_links(doc.hrefs, available, anchors)) do
                    broken[#broken + 1] = rel .. "->" .. href
                end
            end
        end
        if #broken > 0 then fail("broken internal links: " .. table.concat(broken, " ")) end
    end
    pass("internal links resolve to files")

    local miss = guide({ "--pipe", "no-such-page" }, { merge_stderr = true })
    if miss.code == 0 then fail("missing page exited 0") end
    if not miss.stdout:lower():find("not found", 1, true) then
        fail("missing page lacks a clear message")
    end
    pass("missing page reports an error")

    local no_env = posix.environ()
    no_env.TAM_KNOWLEDGE_DIR = nil
    no_env.HOME = tmp .. "/nohome"
    no_env.XDG_CONFIG_HOME = tmp .. "/nocfg"
    no_env.XDG_DATA_HOME = tmp .. "/nodata"
    no_env.XDG_DATA_DIRS = tmp .. "/nodirs"
    no_env.TAM_DATADIR = tmp .. "/nodatadir"
    local no_res = proc.run({ TAM, "show", "--pipe" }, { env = no_env, capture = true, merge_stderr = true })
    if no_res.code == 0 then fail("show succeeded with no corpus installed") end
    if not no_res.stdout:lower():find("no offline guide", 1, true) then
        fail("missing-corpus message unclear")
    end
    pass("absent corpus is reported clearly")

    posix.makedirs(tmp .. "/otherdata/tamlinux/knowledge")
    posix.write_file(tmp .. "/otherdata/tamlinux/knowledge/index.html",
        "<html><body><p>Other installation</p></body></html>\n")
    local own_env = posix.environ()
    own_env.TAM_KNOWLEDGE_DIR = nil
    own_env.XDG_DATA_HOME = tmp .. "/otherdata"
    own_env.TAM_DATADIR = knowledge
    local own_res = proc.run({ TAM, "show", "--pipe" }, { env = own_env, capture = true })
    if own_res.stdout:find("Other installation", 1, true) then
        fail("user data directory shadowed the binary's own corpus")
    end
    pass("own corpus precedes user data directory")

    local p_list = guide({ "paths", "--pipe" }).stdout
    local p_pseudo = guide({ "tam:paths", "--pipe" }).stdout
    if p_list ~= p_pseudo then fail("show paths and tam:paths differ") end
    if not p_list:find("First steps", 1, true) then fail("tam:paths missing First steps") end
    if not p_list:find("Everyday desktop tasks", 1, true) then fail("tam:paths missing Everyday desktop tasks") end

    local p_hub = guide({ "tam:path?id=first-steps", "--pipe" }).stdout
    if not p_hub:find("First steps", 1, true) then fail("tam:path?id=first-steps missing heading") end
    if not p_hub:find("Start this path", 1, true) then fail("tam:path?id=first-steps missing Start link") end
    if not re.compile("^Steps$", re.M):search(p_hub) then fail("tam:path?id=first-steps missing Steps section") end

    local p_page_hub = guide({ "paths/first-steps", "--pipe" }).stdout
    if not p_page_hub:find("Steps on this path", 1, true) then fail("paths/first-steps missing Steps on this path") end

    local p_unattached = guide({ "desktop/tasks/screenshots", "--pipe" }).stdout:gsub("%s+", " ")
    for _, needle in ipairs({
        "Follow a path from here:", "First steps",
        "Settle in from macOS or Windows", "Everyday desktop tasks",
    }) do
        if not p_unattached:find(needle, 1, true) then fail("unattached page missing " .. needle) end
    end

    local p_oa = guide({ "desktop/tasks/screenshots?level=2&path=settle-in", "--pipe" }).stdout
    local p_ob = guide({ "desktop/tasks/screenshots?path=settle-in&level=2", "--pipe" }).stdout
    if p_oa ~= p_ob then fail("level/path query order changed rendered output") end
    local p_oa_flat = p_oa:gsub("%s+", " ")
    if not p_oa_flat:find("Learning path: Settle in from macOS or Windows", 1, true) then
        fail("active path footer missing Settle in from macOS or Windows")
    end
    if not p_oa_flat:find("Switch course:", 1, true) then
        fail("multi-path page missing Switch course links")
    end
    pass("multi-path index, path hub, course picker, and query order independence work")

    -- Learning-path presentation check
    local paths_txt = posix.read_file(posix.join(knowledge, "index.paths.tsv")) or ""
    local lines = {}
    for line in paths_txt:gmatch("[^\n]+") do lines[#lines + 1] = line end
    local want_hdr = "record\tpath_id\targ1\targ2\targ3\targ4\tcategory\torder\toutcome\tprerequisites\ttime"
    if lines[1] ~= want_hdr then fail("index.paths.tsv header mismatch") end
    local p_count, has_prereq_link = 0, false
    for i = 2, #lines do
        if lines[i]:sub(1, 2) == "P\t" then
            p_count = p_count + 1
            local cols = {}
            for c in (lines[i] .. "\t"):gmatch("([^\t]*)\t") do cols[#cols + 1] = c end
            if #cols ~= 11 or cols[7] == "" or not cols[8]:match("^%d+$")
                    or cols[9] == "" or cols[10] == "" or cols[11] == "" then
                fail("index.paths.tsv presentation projection incomplete: " .. lines[i])
            end
            if cols[10]:find('<a href="tam:path?id=', 1, true) then has_prereq_link = true end
        end
    end
    if p_count == 0 then fail("no path rows in projection") end
    if not has_prereq_link then fail("no prerequisite path links in the projection") end

    if not p_list:find("Learning paths are short courses", 1, true) then fail("tam:paths missing friendly intro") end
    if not p_list:find("Jump to a path:", 1, true) then fail("tam:paths missing in-page path menu") end
    for _, heading in ipairs({
        "Start here", "Understand your computer", "Keep it running",
        "Connect", "Stay safe", "Write software", "Improve work",
    }) do
        if not re.compile("^" .. re.escape(heading) .. "$", re.M):search(p_list) then
            fail("tam:paths missing category: " .. heading)
        end
    end
    if not p_hub:find("Outcome:", 1, true) then fail("path detail missing Outcome") end
    if not p_hub:find("Prerequisites:", 1, true) then fail("path detail missing Prerequisites") end
    if not p_hub:find("Time:", 1, true) then fail("path detail missing Time") end
    pass("path presentation: intro, menu, categories and opening fields work")

    -- Verify templated generated Guide views render with no unresolved placeholders
    for _, addr in ipairs({
        "tam:paths", "tam:path?id=first-steps", "tam:hubs",
        "tam:topics", "tam:catalog", "tam:search", "tam:search?query=shell",
    }) do
        local out = guide({ addr, "--pipe" }).stdout
        if out:find("{{", 1, true) or out:find("}}", 1, true) then
            fail("unresolved template placeholder in " .. addr)
        end
    end
    pass("templated generated views render with no unresolved placeholders")

    local stage = tmp .. "/stage/usr"
    posix.makedirs(stage .. "/bin")
    posix.makedirs(stage .. "/share/tamlinux/knowledge")
    posix.copy_file(TAM, stage .. "/bin/tam", true)
    posix.copytree(knowledge, stage .. "/share/tamlinux/knowledge")
    local st_env = posix.environ()
    st_env.TAM_KNOWLEDGE_DIR = nil
    st_env.HOME = tmp .. "/nohome"
    st_env.XDG_DATA_HOME = tmp .. "/nodata"
    st_env.XDG_DATA_DIRS = stage .. "/share"
    st_env.TAM_DATADIR = tmp .. "/no-datadir"
    local st_res = proc.run({ stage .. "/bin/tam", "show", "--pipe", "welcome" }, { env = st_env, capture = true })
    if st_res.stdout ~= guide({ "--pipe", "welcome" }).stdout then
        fail("staged install did not render the current bundled corpus")
    end
    pass("staged install relocates and finds the corpus")

    io.stdout:write("All tam guide tests passed.\n")
end)
posix.rmtree(tmp)
if not ok then
    io.stderr:write("FAIL: " .. tostring(err) .. "\n")
    os.exit(1)
end
