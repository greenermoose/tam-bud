-- Grow Tamlinux on the system that is running: get what the guided install
-- needs, run it, and set up the services a desktop wants after a restart.
local drive = require("tam_rootstock.drive")
local source = require("tam_rootstock.source")
local tools = require("tam_rootstock.tools")
local quote = drive.quote
local M = {}

M.repositories = "https://github.com/greenermoose"

-- The pinned revision of one component, from the text of components.lock.
function M.pin(lock, name)
    for line in lock:gmatch("[^\n]+") do
        local found, revision = line:match("^(%S+)%s+(%x+)$")
        if found == name and #revision == 40 then return revision end
    end
    error("components.lock has no revision for " .. name, 0)
end

-- True on an installed system. Live systems run from a memory overlay.
function M.installed(mounts)
    local kind
    for line in mounts:gmatch("[^\n]+") do
        local point, name = line:match("^%S+ (%S+) (%S+)")
        if point == "/" then kind = name end
    end
    return kind ~= nil and kind ~= "overlay" and kind ~= "tmpfs" and kind ~= "squashfs"
        and kind ~= "ramfs" and kind ~= "rootfs"
end

-- The address that component repositories are under, as base/NAME.git. It goes
-- into shell commands, so only plain addresses are accepted.
function M.git_base(value)
    if not value then return M.repositories end
    local base = value:gsub("/+$", "")
    local scheme, rest = base:match("^(%l+)://(.+)$")
    local plain = rest and not rest:find("[^%w._~:/-]") and not ("/" .. rest .. "/"):find("/../", 1, true)
    if plain and scheme == "file" then
        plain = rest:match("^/[^:]+$") ~= nil
    elseif plain and (scheme == "https" or scheme == "http" or scheme == "git") then
        local host = rest:match("^[^/]*")
        plain = (host:match("^%w[%w.-]*$") or host:match("^%w[%w.-]*:%d+$")) ~= nil
    else
        plain = false
    end
    assert(plain, "--git-base needs a plain https://, http://, git:// or file:/// address")
    return base
end

-- Make parent/name a checkout of the pinned revision, fetching from base. A
-- clone left by an earlier run is pointed at base first. run takes a command.
-- A new clone gets its name once its files are on the disk, or a power cut could
-- leave a clone of empty files. Checkout keeps changed files, and so empty ones.
function M.clone(base, name, parent, revision, run)
    local path = parent .. "/" .. name
    local partial = parent .. "/." .. name .. ".partial"
    local url = base .. "/" .. name .. ".git"
    run(("{ test -d %s/.git || { rm -rf %s && git clone -q --no-checkout %s %s && git -C %s checkout -q --detach %s"
        .. " && sync && mv -T %s %s; }; }"):format(path, partial, url, partial, partial, revision, partial, path)
        .. (" && git -C %s remote set-url origin %s && git -C %s -c core.fsync=all fetch -q origin"
        .. " && git -C %s checkout -q --detach %s && sync"):format(path, url, path, path, revision)
        .. (" && { test -z \"$(git -C %s status --porcelain --untracked-files=no)\" ||"
        .. " { echo '%s has changed or damaged files. Move it away and run this again.' >&2; exit 1; }; }")
            :format(path, path))
end

-- libtam beside tam-bud holds the modules Grow loads, so it must be the pinned
-- one. A clone on a branch or with changes is someone's work and is not moved.
function M.libtam(base, parent, revision, run)
    local path = parent .. "/libtam"
    if os.execute("test -d " .. quote(path .. "/lua")) then
        assert(os.execute("test -d " .. quote(path .. "/.git")),
            path .. " is not a Git clone; move it away so that Grow can fetch the pinned one")
        local git = "git -C " .. quote(path)
        local clean = os.execute(('test -z "$(%s status --porcelain)"'):format(git))
        if clean and os.execute(('test "$(%s rev-parse HEAD)" = %s'):format(git, revision)) then return end
        assert(clean and not os.execute(git .. " symbolic-ref -q HEAD >/dev/null"),
            path .. " is on a branch or has changes, and is not the pinned " .. revision .. "; move it away")
    end
    M.clone(base, "libtam", parent, revision, run)
end

function M.check(options)
    local user = options.user
    assert(user and #user <= 32 and user:match("^%l[%l%d_-]*$") and user ~= "root",
        "--user needs the name of your regular account")
    assert(not options.ref or options.ref:match("^[%w][%w._/-]*$"), "--ref is not a Git revision")
    assert(not options.jobs or options.jobs:match("^[1-9]%d?$"), "--jobs needs a number from 1 to 99")
end

-- What goes in front of a package command so that it uses the chosen mirror or
-- USB folder, or nil for the system's own. gentoo.lua does this for Portage.
function M.site(options)
    if options.source.official or not options.stock.server_files then return nil end
    local words = source.site_from(options.stock, options.source.url(""):match("^(.-)/*$"))
    for index, word in ipairs(words) do words[index] = quote(word) end
    return table.concat(words, " ")
end

function M.describe(options, stock)
    M.site(options) -- a source that cannot be used stops here, before any change
    return table.concat({
        ("Grow Tamlinux on this running %s, building as %s."):format(stock.title, options.user),
        ("Revision: %s from %s."):format(options.ref or "the newest on the main branch", options.repositories),
        ("Packages come from %s."):format(options.source.official and "the sites this system is set to use"
            or options.source.base),
        "It adds packages, builds Tamlinux, and turns on the desktop's services for",
        "the next start. Nothing that is running now is stopped.",
    }, "\n")
end

local function read_pipe(command)
    local pipe = assert(io.popen(command))
    local text = pipe:read("a")
    assert(pipe:close(), "failed: " .. command)
    return (text:gsub("%s+$", ""))
end

function M.run(options, log)
    local stock = options.stock
    local function run(command)
        log("  " .. command)
        assert(os.execute(command), "failed: " .. command)
    end
    local function step(text) log("== " .. text) end
    assert(read_pipe("id -u") == "0", "run this as root")
    assert(read_pipe("id -u " .. quote(options.user)) ~= "0", options.user .. " is not a regular account")
    local home = read_pipe("getent passwd " .. quote(options.user) .. " | cut -d: -f6")
    assert(home:match("^/[%w._/-]+$"), "no usable home directory for " .. options.user)

    local work = options.work or home .. "/.cache/tamlinux"
    local repos = work .. "/repos"
    -- Builds and clones run as the regular user, never as root.
    local function as_user(command)
        run(("cd / && runuser -u %s -- env -i HOME=%s USER=%s LOGNAME=%s LANG=C.UTF-8 PATH=/usr/bin:/bin"
            .. " GIT_TERMINAL_PROMPT=0 sh -ec %s"):format(options.user, home, options.user, options.user, quote(command)))
    end
    local site = M.site(options)
    local function packages(command)
        log("  " .. command)
        local whole = site and site .. " /bin/sh -c " .. quote(command) or command
        assert(os.execute(whole), "failed: " .. command)
    end
    local ctx = { run = run, step = step, source = options.source, user = options.user }
    function ctx.write(path, text)
        local file = assert(io.open(path, "wb"))
        assert(file:write(text))
        assert(file:close())
    end

    assert(os.execute(("cd / && runuser -u %s -- test -r %s"):format(options.user, quote(options.main))),
        options.user .. " cannot read " .. options.main .. "; copy tam-bud to /opt/tam-bud and run it there")
    tools.ensure(options.name, { "git", "make", "cc" }, packages)
    run(tools.batch_writes)
    step("Get the Tamlinux version to grow")
    -- Root's own copy: package recipes must not be writable by a user.
    M.clone(options.repositories, "tamlinux", "/opt", options.ref or "origin/main", run)
    ctx.cultivar = "/opt/tamlinux"
    local ref = read_pipe("git -C /opt/tamlinux rev-parse HEAD")
    local lock = source.read("/opt/tamlinux/components.lock")
    local moon = M.pin(lock, "tam-moon")
    -- Grow loads shared modules from the libtam folder beside tam-bud.
    local parent = assert(options.main:match("^(.*)/[^/]+/grow/main%.lua$"), "keep tam-bud in a folder of its own")
    M.libtam(options.repositories, parent, M.pin(lock, "libtam"), run)

    step("Get Lua 5.5")
    stock.grow_packages(setmetatable({ run = packages }, { __index = ctx }))

    step("Build tam-moon, whose modules Grow needs")
    as_user("mkdir -p " .. repos .. " " .. work .. "/work")
    M.clone(options.repositories, "tam-moon", repos, moon, as_user)
    -- Start clean: an interrupted build may have left empty object files.
    as_user(("rm -rf %s/tam-moon/build && make -j\"$(nproc)\" -C %s/tam-moon LUA=lua5.5 MAKE_TIMER="
        .. " && make -C %s/tam-moon LUA=lua5.5 MAKE_TIMER= install"):format(repos, repos, repos))
    run(("install -D -m 755 -t /root/.local/lib/lua/5.5 %s/.local/lib/lua/5.5/ffi.so %s/.local/lib/lua/5.5/bit.so")
        :format(home, home))

    step("Install packages, build Tamlinux and place it")
    local command = { "cd " .. quote(home) .. " && " .. (stock.environment or "") .. "lua5.5 -E",
        quote(options.main), "guide --yes --source internet",
        "--repos", repos, "--work", work .. "/work", "--cultivar 'Newport Beauty' --cultivar-ref", ref,
        "--build-user", options.user, "--root /", "--base-url", quote(options.repositories) }
    if options.jobs then command[#command + 1] = "--jobs " .. options.jobs end
    if not options.source.official then
        command[#command + 1] = "--pkg-url " .. quote(options.source.url(""):match("^(.-)/*$"))
    end
    run(table.concat(command, " "))

    step("Do the service steps listed above, for the next start")
    stock.desktop_services(ctx)
    step("Write everything to the drive")
    run("sync")
end

return M
