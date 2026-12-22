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

function M.check(options)
    local user = options.user
    assert(user and #user <= 32 and user:match("^%l[%l%d_-]*$") and user ~= "root",
        "--user needs the name of your regular account")
    assert(not options.ref or options.ref:match("^[%w][%w._/-]*$"), "--ref is not a Git revision")
    assert(not options.jobs or options.jobs:match("^[1-9]%d?$"), "--jobs needs a number from 1 to 99")
end

function M.describe(options, stock)
    return table.concat({
        ("Grow Tamlinux on this running %s, building as %s."):format(stock.title, options.user),
        ("Revision: %s from %s."):format(options.ref or "the newest on the main branch", options.repositories),
        ("Packages come from %s."):format(options.source.base),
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

    local work = home .. "/.cache/tamlinux"
    local repos = work .. "/repos"
    -- Builds and clones run as the regular user, never as root.
    local function as_user(command)
        run(("cd / && runuser -u %s -- env -i HOME=%s USER=%s LOGNAME=%s LANG=C.UTF-8 PATH=/usr/bin:/bin"
            .. " GIT_TERMINAL_PROMPT=0 sh -ec %s"):format(options.user, home, options.user, options.user, quote(command)))
    end
    local function clone(name, folder, revision, as)
        local path = folder .. "/" .. name
        as(("test -d %s/.git || git clone -q --no-checkout %s/%s.git %s; git -C %s fetch -q origin;"
            .. " git -C %s checkout -q --detach %s"):format(
            path, options.repositories, name, path, path, path, revision))
    end
    local ctx = { run = run, step = step, source = options.source, user = options.user }
    function ctx.write(path, text)
        local file = assert(io.open(path, "wb"))
        assert(file:write(text))
        assert(file:close())
    end

    assert(os.execute(("cd / && runuser -u %s -- test -r %s"):format(options.user, quote(options.main))),
        options.user .. " cannot read " .. options.main .. "; copy tam-bud to /opt/tam-bud and run it there")
    tools.ensure(options.name, { "git", "make", "cc" }, run)
    run(tools.batch_writes)
    step("Get the Tamlinux version to grow")
    -- Root's own copy: package recipes must not be writable by a user.
    clone("tamlinux", "/opt", options.ref or "origin/main", run)
    ctx.cultivar = "/opt/tamlinux"
    local ref = read_pipe("git -C /opt/tamlinux rev-parse HEAD")
    local lock = source.read("/opt/tamlinux/components.lock")
    local moon = M.pin(lock, "tam-moon")
    -- Grow loads shared modules from the libtam folder beside tam-bud.
    local parent = assert(options.main:match("^(.*)/[^/]+/grow/main%.lua$"), "keep tam-bud in a folder of its own")
    if not os.execute("test -d " .. quote(parent .. "/libtam/lua")) then
        clone("libtam", parent, M.pin(lock, "libtam"), run)
    end

    step("Get Lua 5.5")
    stock.grow_packages(ctx)

    step("Build tam-moon, whose modules Grow needs")
    as_user("mkdir -p " .. repos .. " " .. work .. "/work")
    clone("tam-moon", repos, moon, as_user)
    as_user(("make -j\"$(nproc)\" -C %s/tam-moon LUA=lua5.5 MAKE_TIMER= && make -C %s/tam-moon LUA=lua5.5 MAKE_TIMER= install")
        :format(repos, repos))
    run(("install -D -m 755 -t /root/.local/lib/lua/5.5 %s/.local/lib/lua/5.5/ffi.so %s/.local/lib/lua/5.5/bit.so")
        :format(home, home))

    step("Install packages, build Tamlinux and place it")
    local command = { "cd " .. quote(home) .. " && " .. (stock.environment or "") .. "lua5.5 -E",
        quote(options.main), "guide --yes --source internet",
        "--repos", repos, "--work", work .. "/work", "--cultivar 'Bear Swamp' --cultivar-ref", ref,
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
