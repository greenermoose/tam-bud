-- Replace one system on a drive that holds several, from a new image. The new
-- one is written beside the old one and takes over its people, passwords,
-- keys and home folders. Only then do the two change places, by renaming, so
-- the other systems, the partitions and the encryption are never touched.
local drive = require("tam_rootstock.drive")
local source = require("tam_rootstock.source")
local tools = require("tam_rootstock.tools")
local prepare = require("tam_rootstock.prepare")
local layout = require("tam_rootstock.image")
local pack = require("tam_rootstock.pack")
local quote = drive.quote
local M = {}

M.tools = { "btrfs", "blkid", "tar", "zstd", "sha256sum" }
M.top = "/mnt/tamlinux.top"
M.efi = "/efi"
-- Kept beside the old kernels until the old system is dropped.
M.menu_file = "tam-menu"
-- Work on a copy of the menu, and rename it when everything else is ready.
M.new_conf = "limine.conf.tam-new"

-- What makes the computer the same one to its user and its network. Settings
-- made elsewhere under /etc are not carried: they may not fit the new system.
M.files = {
    "/etc/machine-id", "/etc/localtime", "/etc/timezone", "/etc/subuid", "/etc/subgid",
    "/etc/ssh/ssh_host_*", "/etc/NetworkManager/system-connections", "/var/lib/bluetooth",
}
M.folders = { "/home", "/root", "/srv" }
-- Grow puts Lua libraries here. They belong to the system, not to its people.
M.own = { ["/root"] = ".local/lib/lua" }

local function exists(path) return os.execute("test -e " .. quote(path)) == true end

local function capture(command)
    local pipe = assert(io.popen(command))
    local text = pipe:read("a")
    assert(pipe:close(), "failed: " .. command)
    return (text:gsub("%s+$", ""))
end

local function known(name)
    for _, item in ipairs(layout.rootstocks) do if item == name then return true end end
    return false
end

-- The system that is running, and the device its Btrfs is on.
function M.running(root)
    root = root or ""
    local ok, settings = pcall(source.read, root .. "/etc/tam-bud-boot")
    assert(ok, "this system does not share a drive written with image restore, so it cannot replace another")
    local name = settings:match("name=(%l+)")
    local found
    for line in source.read(root .. "/proc/self/mountinfo"):gmatch("[^\n]+") do
        local top, point = line:match("^%d+ %d+ %S+ (%S+) (%S+)")
        local kind, device = line:match(" %- (%S+) (%S+)")
        if point == "/" then found = { top = top, kind = kind, device = device } end
    end
    assert(name and found and found.kind == "btrfs" and found.top == "/@" .. name,
        "this system was not started as @" .. tostring(name) .. " from its shared drive")
    return { name = name, device = found.device }
end

-- One system's part of the Limine menu, marks included.
function M.section(conf, name)
    local first, last = "# tam-bud kernels " .. name .. ": start\n", "# tam-bud kernels " .. name .. ": end\n"
    local from = ("\n" .. conf):find("\n" .. first, 1, true)
    local _, to = conf:find(last, from or 1, true)
    assert(from and to, "the Limine menu has no part for " .. name)
    return conf:sub(from, to), from, to
end

function M.put_section(conf, name, text)
    local _, from, to = M.section(conf, name)
    return conf:sub(1, from - 1) .. text .. conf:sub(to + 1)
end

local function fields(line)
    local found = {}
    for item in (line .. ":"):gmatch("([^:]*):") do found[#found + 1] = item end
    return found
end

-- The people of a system, from its passwd, group and shadow files. 1000 and up
-- are people; lower numbers belong to the system and may differ in the new one.
function M.people(passwd, group, shadow)
    local function person(number)
        number = tonumber(number)
        return number and number >= 1000 and number < 60000
    end
    local found = { users = {}, groups = {}, shadow = {} }
    local member = {}
    for line in group:gmatch("[^\n]+") do
        local item = fields(line)
        if person(item[3]) then found.groups[#found.groups + 1] = { name = item[1], gid = item[3] } end
        for name in (item[4] or ""):gmatch("[^,]+") do
            member[name] = member[name] or {}
            table.insert(member[name], item[1])
        end
    end
    local wanted = { root = true }
    for line in passwd:gmatch("[^\n]+") do
        local item = fields(line)
        if person(item[3]) then
            wanted[item[1]] = true
            found.users[#found.users + 1] = { name = item[1], uid = item[3], gid = item[4], comment = item[5],
                home = item[6], shell = item[7], groups = member[item[1]] or {} }
        end
    end
    for line in shadow:gmatch("[^\n]+") do
        local name = fields(line)[1]
        if wanted[name] then found.shadow[name] = line end
    end
    assert(found.shadow.root, "the old system has no password entry for root")
    return found
end

-- The new shadow file: the old line for each person and root, the rest as is.
function M.shadow(text, old)
    local seen, out = {}, {}
    for line in text:gmatch("[^\n]+") do
        local name = fields(line)[1]
        out[#out + 1] = old[name] or line
        seen[name] = true
    end
    for name in pairs(old) do assert(seen[name], "the new system has no account for " .. name) end
    return table.concat(out, "\n") .. "\n"
end

local function group_names(text)
    local found = {}
    for line in text:gmatch("[^\n]+") do found[line:match("^[^:]*")] = true end
    return found
end

-- The commands that make the old people in the new system, and the groups
-- that it does not have. has(shell) tells whether the new system holds it.
function M.account_commands(people, groups, extra, admin, has)
    local commands, missing = {}, {}
    local present = group_names(groups)
    for _, group in ipairs(people.groups) do
        if not present[group.name] then
            commands[#commands + 1] = ("groupadd -g %s %s"):format(group.gid, quote(group.name))
            present[group.name] = true
        end
    end
    for _, user in ipairs(people.users) do
        commands[#commands + 1] = ("useradd -M -u %s -g %s -d %s -s %s -c %s %s"):format(user.uid, user.gid,
            quote(user.home), quote(has(user.shell) and user.shell or "/bin/bash"), quote(user.comment),
            quote(user.name))
        local wanted, listed, runs = {}, {}, false
        local function join(name)
            if listed[name] then return end
            listed[name] = true
            if present[name] then wanted[#wanted + 1] = name
            else missing[#missing + 1] = user.name .. " in " .. name end
        end
        for _, name in ipairs(user.groups) do
            join(name)
            runs = runs or name == admin
        end
        -- Groups that this Tamlinux gives whoever looks after the computer.
        if runs then for name in extra:gmatch("[^,]+") do join(name) end end
        if #wanted > 0 then
            commands[#commands + 1] = ("usermod -aG %s %s"):format(quote(table.concat(wanted, ",")), quote(user.name))
        end
    end
    return commands, missing
end

-- Give the system at to the folder that from has. Cut off at any point, it
-- can run again: to's own folder waits beside it as .was until the end.
function M.folder_command(from, to, path)
    local new, was, keep = to .. path .. ".tam", to .. path .. ".was", ""
    if M.own[path] then
        local own = M.own[path]
        keep = (" && rm -rf %s/%s && { test ! -d %s%s/%s || { mkdir -p %s/%s && cp -a %s%s/%s/. %s/%s; }; }")
            :format(new, own, to, path, own, new, own, to, path, own, new, own)
    end
    return ("test ! -d %s%s || { { test ! -d %s || { rm -rf %s%s && mv %s %s%s; }; } && rm -rf %s"):format(from, path,
            was, to, path, was, to, path, new)
        .. (" && cp -a --reflink=always %s%s %s%s && sync"):format(from, path, new, keep)
        .. (" && { test ! -d %s%s || mv %s%s %s; } && mv %s %s%s && sync && rm -rf %s; }"):format(to, path, to, path,
            was, new, to, path, was)
end

local function carry(ctx, info, system, old, log)
    local target, run = ctx.target, ctx.run
    local function each(path)
        -- Unquoted, for the host key pattern; every path here is a plain one of ours.
        run(("for f in %s%s; do [ -e \"$f\" ] || [ -L \"$f\" ] || continue; d=%s${f#%s}; rm -rf \"$d\";"
            .. " mkdir -p \"${d%%/*}\" && cp -a \"$f\" \"$d\" || exit 1; done"):format(old, path, target, old))
    end
    for _, path in ipairs(M.files) do each(path) end
    for _, path in ipairs(M.folders) do
        run(M.folder_command(old, target, path))
    end
    -- Fills in only what the old system did not have.
    ctx.chroot(system.keys)

    local people = M.people(source.read(old .. "/etc/passwd"), source.read(old .. "/etc/group"),
        source.read(old .. "/etc/shadow"))
    local commands, missing = M.account_commands(people, source.read(target .. "/etc/group"), system.groups,
        info.stock.admin_group, function(shell)
            return shell and shell:match("^/[%w/._-]+$") and pcall(ctx.capture, "test -x " .. shell)
        end)
    for _, command in ipairs(commands) do ctx.chroot(command) end
    ctx.write("/etc/shadow", M.shadow(source.read(target .. "/etc/shadow"), people.shadow))
    for _, text in ipairs(missing) do log("  Not carried over, because the new system has no such group: " .. text) end
end

-- Mount the whole Btrfs, run work(top), and let go of it whatever happens.
local function with_top(device, run, work)
    assert(not os.execute("mountpoint -q " .. M.top), M.top .. " is in use; is another replacement running?")
    prepare.mount(M.top, "noatime,subvolid=5", device, run)
    local ok, reason = xpcall(work, os.getenv("TAM_DEBUG") and debug.traceback or function(text)
        return (tostring(text):gsub("^[^\n]-%.lua:%d+: ", ""))
    end, M.top)
    os.execute("sync; umount " .. M.top .. " && rmdir " .. M.top)
    if not ok then error(reason, 0) end
end

local function delete(path, run)
    run(("test ! -d %s || btrfs -q subvolume delete -R %s"):format(path, path))
end

-- Each step is on the drive before the next begins, so that undo can tell how
-- far a power cut let it get.
function M.switch_commands(top, efi, name)
    return {
        ("mv %s/@%s %s/@%s-old && sync"):format(top, name, top, name),
        ("mv %s/@%s-new %s/@%s && sync"):format(top, name, top, name),
        ("mv %s/%s %s/%s-old && sync"):format(efi, name, efi, name),
        ("mv %s/%s-new %s/%s && sync"):format(efi, name, efi, name),
        ("mv %s/%s %s/limine.conf && sync"):format(efi, M.new_conf, efi),
    }
end

function M.check(options)
    local image = pack.read_image(options.images and options.images[1])
    assert(#options.images == 1, "image replace takes one --image")
    image.folder = options.images[1]
    image.stock = require("tam_rootstock." .. image.rootstock)
    local here = M.running()
    local name = image.rootstock
    assert(name ~= here.name, ("%s is running. Start another system of this drive to replace it"):format(image.stock.title))
    local conf = source.read(M.efi .. "/limine.conf")
    local menu = M.section(conf, name)
    if menu:find(image.stock.unlock:match("^[^=]+="), 1, true) then pack.check_encrypt({ image }) end
    local missing = tools.missing(M.tools)
    assert(#missing == 0, "missing here: " .. table.concat(missing, " "))
    return image, here, menu
end

local function free(path)
    return math.tointeger(tonumber(capture("df -Pk " .. path .. " | awk 'END { print $4 }'"))) * 1024
end

-- Room for the new system beside the old one, with 1 GiB to spare, and for its
-- kernels beside the old ones.
function M.check_room(info, roots, boot)
    local root, kernels = math.tointeger(tonumber(info.installed_kib)), math.tointeger(tonumber(info.boot_kib))
    assert(root and kernels, info.folder .. " does not say how large it is")
    assert(roots > root * 1024 + 2 ^ 30, ("the drive has %.1f GiB free, and the new system needs %.1f GiB")
        :format(roots / 2 ^ 30, root / 2 ^ 20 + 1))
    assert(boot > kernels * 1024 + layout.loader, ("the boot partition has %d MiB free, and the new kernels need %d MiB")
        :format(boot // 2 ^ 20, kernels // 1024 + 16))
end

function M.describe(info, here)
    return table.concat({
        ("Replace @%s on the drive this computer started from (%s)."):format(info.rootstock, here.device),
        ("New: %s, Tamlinux %s, checked."):format(info.stock.title, info.product:sub(1, 12)),
        "Kept from the old one: people and passwords, the /home, /root and /srv folders, SSH host",
        "  keys, computer name, time zone, and saved networks and Bluetooth devices.",
        "Not kept: programs you installed and other settings under /etc.",
        ("The old system stays on the drive as @%s-old, out of the menu, until you drop it."):format(info.rootstock),
        "Partitions, encryption, the Limine program and the other systems do not change.",
    }, "\n")
end

function M.replace(options, info, here, menu, log)
    local run = prepare.runner(log)
    local name = info.rootstock
    local efi = M.efi
    with_top(here.device, run, function(top)
        local old, new = top .. "/@" .. name, top .. "/@" .. name .. "-new"
        assert(not exists(old .. "-old") and not exists(efi .. "/" .. name .. "-old"),
            ("an old %s is still here. Drop it from the new one, or undo that replacement first"):format(name))
        assert(exists(old .. "/etc/passwd"), "this drive holds no " .. name)
        local function clean()
            delete(new, run)
            run(("rm -rf %s/%s-new %s/%s %s/%s/%s"):format(efi, name, efi, M.new_conf, efi, name, M.menu_file))
        end
        -- Left by a replacement that was cut off before it changed anything.
        clean()
        M.check_room(info, free(top), free(efi))
        run(tools.batch_writes)
        run("btrfs -q subvolume create " .. new)
        local boot = capture("awk '$2 == \"" .. efi .. "\" { print $1 }' /proc/mounts | tail -n 1")
        local hostname = source.read(old .. "/etc/hostname"):match("^%s*([%w.-]+)")
        assert(hostname, "the old system has no computer name")
        local ids = { root = drive.uuid(here.device), boot = drive.uuid(boot) }
        local ok, reason = pcall(pack.place, { hostname = hostname }, info, ids, here.device, boot, log, {
            subvolume = "@" .. name .. "-new",
            folder = name .. "-new",
            conf = "/efi/" .. M.new_conf,
            people = function(ctx, system)
                carry(ctx, info, system, old, log)
                -- The image may hold an older tam-bud, which cannot drop the old system.
                run("rm -rf " .. ctx.target .. "/opt/tam-bud/grow")
                prepare.put_bud(ctx, options)
            end,
        })
        os.execute("rmdir " .. pack.target .. " 2>/dev/null")
        if not ok then
            pcall(clean)
            error(tostring(reason) .. "\nNothing was replaced. @" .. name .. " is as it was.", 0)
        end
        log("== Change places")
        prepare.save(efi .. "/" .. name .. "/" .. M.menu_file, menu)
        run("sync")
        local switched, why = pcall(function()
            for _, command in ipairs(M.switch_commands(top, efi, name)) do run(command) end
        end)
        if not switched then
            error(tostring(why) .. "\n@" .. name .. " is halfway. Put the old one back: sh grow/start.sh image undo --rootstock "
                .. name .. " --apply", 0)
        end
    end)
end

function M.check_undo(options)
    local name = options.rootstock
    assert(name, "name the system to put back: --rootstock is missing")
    assert(known(name), "no such system: " .. name)
    local here = M.running()
    assert(name ~= here.name, name .. " is running. Start another system of this drive to put the old one back")
    return here
end

-- Works from any point at which a replacement or an undo was cut off.
function M.undo(name, here, log)
    local run = prepare.runner(log)
    local efi = M.efi
    with_top(here.device, run, function(top)
        local now, old, new = top .. "/@" .. name, top .. "/@" .. name .. "-old", top .. "/@" .. name .. "-new"
        local kernels = efi .. "/" .. name
        local saved = kernels .. "-old/" .. M.menu_file
        -- The last ones are what an undo that was cut off may still have to remove.
        assert(exists(old) or exists(kernels .. "-old") or exists(kernels .. "/" .. M.menu_file) or exists(new)
            or exists(kernels .. "-new"), "there is no old " .. name .. " to put back")
        if exists(old) then
            if exists(now) then
                log("== Keep the home folders as they are now")
                for _, path in ipairs(M.folders) do
                    run(M.folder_command(now, old, path))
                end
                delete(new, run)
                run(("mv %s %s && sync"):format(now, new))
            end
            log("== Put the old system back")
            run(("mv %s %s && sync"):format(old, now))
        end
        if exists(kernels .. "-old") then
            assert(exists(saved), saved .. " is missing; the menu cannot be put back")
            run(("rm -rf %s-new && { test ! -d %s || mv %s %s-new; } && mv %s-old %s && sync")
                :format(kernels, kernels, kernels, kernels, kernels, kernels))
        end
        if exists(kernels .. "/" .. M.menu_file) then
            local conf = source.read(efi .. "/limine.conf")
            prepare.save(efi .. "/" .. M.new_conf, M.put_section(conf, name, source.read(kernels .. "/" .. M.menu_file)))
            run(("sync && mv %s/%s %s/limine.conf && sync && rm %s/%s"):format(efi, M.new_conf, efi, kernels, M.menu_file))
        end
        delete(new, run)
        run(("rm -rf %s-new"):format(kernels))
    end)
end

-- Only the new system itself may drop the old one: that it runs shows it starts.
function M.drop(here, log)
    local run = prepare.runner(log)
    with_top(here.device, run, function(top)
        local old = top .. "/@" .. here.name .. "-old"
        assert(exists(old) or exists(M.efi .. "/" .. here.name .. "-old"), "there is no old " .. here.name
            .. ". This removes the old copy of the system that is running")
        delete(old, run)
        run(("rm -rf %s/%s-old"):format(M.efi, here.name))
    end)
end

return M
