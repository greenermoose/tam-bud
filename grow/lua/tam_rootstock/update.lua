-- Update one system on a Limine drive made by image restore, with a copy to
-- go back to from another system: one on the same drive, or one on USB.
local boot = require("tam_rootstock.boot_check")
local drive = require("tam_rootstock.drive")
local grow = require("tam_rootstock.grow")
local image = require("tam_rootstock.image")
local luks = require("tam_rootstock.luks")
local prepare = require("tam_rootstock.prepare")
local replace = require("tam_rootstock.replace")
local source = require("tam_rootstock.source")
local quote = drive.quote
local M = {}

local switches = { apply = true, rootstock = true, accept = true, help = true }
local values = { scion = true, user = true, jobs = true, ["git-base"] = true, undo = true,
    drive = true, size = true, serial = true, ["passphrase-file"] = true }

function M.parse(argv)
    local options, index = {}, 2
    while argv[index] do
        local name = argv[index]:match("^%-%-(.+)$")
        assert(name and (switches[name] or values[name]), "unknown update option: " .. argv[index])
        local key = name:gsub("-", "_")
        assert(not options[key], "repeated option: --" .. name)
        if switches[name] then
            options[key] = true
        else
            index = index + 1
            options[key] = argv[index]
            assert(options[key] and not options[key]:match("^%-%-"), "--" .. name .. " needs a value")
        end
        index = index + 1
    end
    if options.help then return options end
    if options.drive or options.size or options.serial or options.passphrase_file then
        assert(options.undo, "--drive, --size, --serial and --passphrase-file are for --undo")
        for _, field in ipairs({ "drive", "size", "serial" }) do
            assert(options[field], "name the drive exactly: --" .. field .. " is missing")
        end
    end
    if options.undo or options.accept then
        assert(not (options.undo and options.accept) and not options.rootstock and not options.scion
            and not options.user and not options.git_base and not options.jobs,
            "--undo and --accept are separate commands")
    else
        assert(options.rootstock or options.scion, "choose --rootstock, --scion REVISION, or both")
        options.ref = options.scion
        if options.scion then
            grow.check(options)
        else
            assert(not options.user and not options.git_base and not options.jobs,
                "--user, --git-base and --jobs are for --scion")
        end
    end
    return options
end

local package_updates = {
    arch = "pacman -Syu --noconfirm",
    alpine = "apk update && apk upgrade",
    -- An update to XBPS itself returns after updating XBPS alone.
    void = "xbps-install -Suy && xbps-install -Suy",
    gentoo = "emerge --color=n --getbinpkg --binpkg-changed-deps=n --with-bdeps=n --autounmask=n -uD @world",
}

function M.package_command(options)
    local command = assert(package_updates[options.name])
    if options.name == "gentoo" then
        if options.source.official then return "emerge --sync && " .. command end
        local base = options.source.url(""):gsub("/+$", "")
        local words = source.portage_from(base .. "/releases/amd64/binpackages/23.0/x86-64")
        for index, word in ipairs(words) do words[index] = quote(word) end
        return "GENTOO_MIRRORS=" .. quote(source.portage_mirror(base)) .. " " .. table.concat(words, " ")
            .. " /bin/sh -ec " .. quote(command)
    end
    local site = grow.site(options)
    return site and site .. " /bin/sh -ec " .. quote(command) or command
end

local function exists(path)
    return os.execute("test -e " .. quote(path)) == true
end

local function delete_subvolume(path, run)
    if exists(path) then run("btrfs -q subvolume delete -R " .. path) end
end

local function clear(copy, run)
    delete_subvolume(copy .. "/root", run)
    delete_subvolume(copy .. "/failed", run)
    delete_subvolume(copy .. "/restoring", run)
    if exists(copy) then run("rm -rf " .. copy .. " && sync") end
end

local boot_id = "/proc/sys/kernel/random/boot_id"
local pending = "/var/lib/tamlinux/pending.json"

local function check_subvolumes(root)
    local pipe = assert(io.popen("btrfs subvolume list -o " .. root))
    local entries = pipe:read("a")
    assert(pipe:close(), "cannot list nested Btrfs subvolumes")
    local prefix = root:sub(#replace.top + 2)
    local carried = {}
    for _, folder in ipairs(replace.folders) do carried[prefix .. folder] = true end
    for line in entries:gmatch("[^\n]+") do
        local path = line:match(" path (.+)$")
        assert(path and carried[path], "unsupported nested subvolume: " .. (path or line))
    end
end

local function save(name, root, copy, run)
    local staging = copy .. ".saving"
    clear(staging, run)
    assert(not exists(root .. "-old"), "finish the image replacement before updating")
    check_subvolumes(root)
    run("mkdir -m 700 " .. staging)
    run("cp -R /boot " .. staging .. "/boot")
    local menu = replace.section(source.read("/efi/limine.conf"), name)
    prepare.save(staging .. "/menu", menu)
    prepare.save(staging .. "/boot-id", source.read(boot_id))
    run("btrfs -q subvolume snapshot -r " .. root .. " " .. staging .. "/root")
    run("sync && mv " .. staging .. " " .. copy .. " && sync")
end

-- Where the tam-bud that a cultivar pins is kept, with its libtam beside it.
M.pinned = "/opt/tam-bud-pin"

local function version(text)
    local major, minor, patch = tostring(text):match("^(%d+)%.(%d+)%.(%d+)")
    assert(major, "not a tam-bud version: " .. tostring(text))
    return tonumber(major) * 1000000 + tonumber(minor) * 1000 + tonumber(patch)
end

-- Whether the pinned tam-bud takes the installed one's place. An installed copy
-- with no VERSION file is older than any that writes one. Never go back.
function M.replaces(pinned, installed)
    return installed == nil or version(pinned) >= version(installed)
end

-- The grow command of the pinned tam-bud.
function M.grow_command(options, revision)
    local words = { "sh", quote(M.pinned .. "/tam-bud/grow/start.sh"), "grow", "--user", quote(options.user),
        "--ref", revision, "--git-base", quote(options.repositories) }
    if options.jobs then words[#words + 1] = "--jobs " .. options.jobs end
    words[#words + 1] = "--apply"
    -- Outside Gentoo, grow runs on an image only when told that it is one.
    if options.name ~= "gentoo" then table.insert(words, 1, "TAM_IMAGE=1") end
    return table.concat(words, " ")
end

-- Grow with the tam-bud that the wanted cultivar pins, because the installed one
-- may be too old to build it. Then keep that one for the next update.
local function scion(options, log, run)
    grow.clone(options.repositories, "tamlinux", "/opt", options.ref, run)
    local pipe = assert(io.popen("git -C /opt/tamlinux rev-parse HEAD"))
    local revision = pipe:read("l")
    assert(pipe:close() and revision and revision:match("^%x+$"), "cannot read the Tamlinux revision")
    local lock = source.read("/opt/tamlinux/components.lock")
    local libtam = grow.pin(lock, "libtam")
    grow.clone(options.repositories, "tam-bud", M.pinned, grow.pin(lock, "tam-bud"), run)
    grow.libtam(options.repositories, M.pinned, libtam, run)
    run(M.grow_command(options, revision))

    local bud = M.pinned .. "/tam-bud"
    local wanted = source.read(bud .. "/VERSION"):match("%S+")
    local installed = exists("/opt/tam-bud/VERSION") and source.read("/opt/tam-bud/VERSION"):match("%S+") or nil
    if not M.replaces(wanted, installed) then
        log("Keeping the installed tam-bud " .. installed .. ", which is newer than " .. wanted .. ".")
        return
    end
    log("== Keep tam-bud " .. wanted .. " for the next update")
    grow.libtam(options.repositories, "/opt", libtam, run)
    prepare.put_bud({ target = "", run = run }, { bud = bud })
end

local function discard(copy, run)
    local retired = copy .. ".discard"
    clear(retired, run)
    run("mv " .. copy .. " " .. retired .. " && sync")
    clear(retired, run)
end

local function restore(name, root, copy, log, run, other)
    local efi = other and other.efi or "/efi"
    local failed, next_root = copy .. "/failed", copy .. "/restoring"
    if not exists(failed) then
        check_subvolumes(root)
        delete_subvolume(next_root, run)
        run("btrfs -q subvolume snapshot " .. copy .. "/root " .. next_root)
        run("sync && mv " .. root .. " " .. failed .. " && sync")
    end
    if exists(next_root) then
        check_subvolumes(failed)
        for _, path in ipairs(replace.folders) do
            if os.execute("btrfs subvolume show " .. failed .. path .. " >/dev/null 2>&1") then
                -- Btrfs does not include nested subvolumes in a snapshot.
                local destination = next_root .. path
                run(("test ! -d %s || rmdir %s"):format(destination, destination))
                run(("mv %s %s && sync"):format(failed .. path, destination))
            else
                run(replace.folder_command(failed, next_root, path))
            end
        end
        run("mv " .. next_root .. " " .. root .. " && sync")
    end
    local conf = efi .. "/limine.conf"
    local menu = replace.put_section(source.read(conf), name, source.read(copy .. "/menu"))
    run(("rm -rf %s/%s && cp -R %s/boot %s/%s"):format(efi, name, copy, efi, name))
    prepare.save(conf .. ".tam-update", menu)
    run("sync && mv " .. conf .. ".tam-update " .. conf .. " && sync")
    log(boot.run(other))
    discard(copy, run)
end

-- A file every mirror of a rootstock has.
local indexes = {
    arch = "core/os/x86_64/core.db",
    alpine = "v3.25/main/x86_64/APKINDEX.tar.gz",
    void = "current/x86_64-repodata",
    gentoo = "releases/amd64/binpackages/23.0/x86-64/Packages",
}

-- Stop before anything is saved or changed if a chosen mirror does not answer.
-- A failure later would leave a saved copy to undo from another system.
function M.reach(options, musl, answers)
    answers = answers or function(command) return os.execute(command) == true end
    if not options.source.official then
        local index = indexes[options.name]
        if options.name == "void" and musl then index = "current/musl/x86_64-musl-repodata" end
        assert(options.source.exists(index),
            "the mirror does not answer: " .. options.source.url(index) .. "\nNothing was changed.")
    end
    if options.scion and options.repositories ~= grow.repositories then
        local url = options.repositories .. "/tamlinux.git"
        assert(answers("GIT_TERMINAL_PROMPT=0 git ls-remote " .. quote(url) .. " >/dev/null 2>&1"),
            "the Git server does not answer: " .. url .. "\nNothing was changed.")
    end
end

local function update_options(options, name)
    options.name = name
    options.stock = require("tam_rootstock." .. name)
    options.source = source.new(os.getenv("TAM_SOURCE_KIND"), os.getenv("TAM_SOURCE"), name, options.stock.official,
        function(command) assert(os.execute(command), "failed: " .. command) end)
    options.repositories = grow.git_base(options.git_base or os.getenv("TAM_GIT_BASE"))
    if options.rootstock then options.packages = M.package_command(options) end
end

-- The kernel settings that open the drive, as its own menu must have them.
function M.settings(stock, root, locked)
    return "root=UUID=" .. root .. (locked and " " .. stock.unlock:format(locked) or "")
end

M.other_efi = "/mnt/tamlinux.efi"

-- Undo on a drive this computer was not started from, such as the internal
-- one after starting from USB. work(device, other) runs with it open.
local function on_other(options, stock, log, run, work)
    -- Look again: the drives may have changed since the plan was shown.
    local chosen = drive.select(drive.list(), options)
    local boot_part, roots = drive.partition(chosen.path, 1), drive.partition(chosen.path, 2)
    local efi = M.other_efi
    assert(not os.execute("mountpoint -q " .. efi), efi .. " is in use; is another undo running?")
    assert(os.execute("command -v cryptsetup >/dev/null") and os.execute("command -v btrfs >/dev/null"),
        "this system needs cryptsetup and btrfs for that")
    local locked, opened
    local ok, reason = pcall(function()
        if os.execute("cryptsetup isLuks " .. roots .. " 2>/dev/null") then
            luks.ready(run)
            locked = drive.uuid(roots)
            local path = options.passphrase_file
            if path then
                luks.open(roots, luks.read(path), run)
            else
                luks.unlock(function(passphrase) return (pcall(luks.open, roots, passphrase, run)) end, log)
            end
            roots, opened = luks.device, true
        end
        prepare.mount(efi, "noatime", boot_part, run)
        work(roots, { efi = efi, running = M.settings(stock, drive.uuid(roots), locked) })
    end)
    os.execute("sync; ! mountpoint -q " .. efi .. " || umount " .. efi .. "; test ! -d " .. efi .. " || rmdir " .. efi)
    if opened then luks.abandon() end
    if not ok then error((tostring(reason):gsub("^[^\n]-%.lua:%d+: ", "")), 0) end
end

local function undo_other(options, name, log, run)
    local chosen = drive.select(drive.list(), options)
    log(("Put the saved %s system back on %s: %s, %.1f GB, serial %s."):format(name, chosen.path, chosen.model,
        chosen.size / 1e9, chosen.serial))
    log("Its current home folders and /srv stay as they are now.")
    if not options.apply then log("Nothing was changed. Add --apply to do it."); return end
    assert(os.execute("test \"$(id -u)\" = 0"), "run this command as root")
    on_other(options, require("tam_rootstock." .. name), log, run, function(device, other)
        replace.with_top(device, run, function(top)
            local root = top .. "/@" .. name
            local copy = root .. "-update"
            assert(exists(copy .. "/root"), "no saved update for " .. name)
            restore(name, root, copy, log, run, other)
        end)
    end)
    log("Take out the USB drive and start " .. name .. ".")
end

function M.run(options, log)
    local here = not options.drive and boot.mounts() or nil
    local name = options.undo or here.name
    local known = false
    for _, stock in ipairs(image.rootstocks) do known = known or stock == name end
    assert(known, "no such system: " .. name)
    local run = prepare.runner(log)
    if options.drive then return undo_other(options, name, log, run) end
    if options.undo then
        assert(name ~= here.name, "start another system of this drive, or one on USB, to put the old one back")
        log("Put the saved " .. name .. " system back, keeping its current home folders and /srv.")
    elseif options.accept then
        log("Discard the saved " .. name .. " system after a successful restart.")
        log(boot.run())
    else
        update_options(options, name)
        M.reach(options, os.execute("test -e /lib/ld-musl-x86_64.so.1") == true)
        assert(not exists(pending), "finish or roll back the pending Grow transaction first")
        if options.scion then
            assert(os.execute("uid=$(id -u " .. quote(options.user) .. ") && test \"$uid\" != 0"),
                "--user must be an existing regular account")
        end
        log(boot.run())
        if options.packages then
            log("Update " .. name .. " packages from " .. (options.source.official and "the configured repositories"
                or options.source.base) .. ".")
        end
        if options.scion then log(grow.describe(options, options.stock)) end
        log("Save a copy of " .. name .. " and check all Limine entries again after the update.")
    end

    if not options.apply then log("Nothing was changed. Add --apply to do it."); return end
    assert(os.execute("test \"$(id -u)\" = 0"), "run this command as root")
    replace.with_top(here.device, run, function(top)
        local root = top .. "/@" .. name
        local copy = root .. "-update"
        if options.undo or options.accept then
            assert(exists(copy .. "/root"), "no saved update for " .. name)
            if options.undo then return restore(name, root, copy, log, run) end
            assert(exists(copy .. "/complete"), "the update did not finish; undo it from another system or from USB")
            assert(source.read(copy .. "/boot-id") ~= source.read(boot_id), "restart into " .. name .. " before accepting")
            return discard(copy, run)
        end
        assert(not exists(copy), "a saved update is already here; accept it after restarting, or undo it from another system or from USB")
        clear(copy .. ".discard", run)
        log("== Save " .. name .. " and its boot files")
        save(name, root, copy, run)
        local ok, reason = pcall(function()
            if options.packages then
                log("== Update " .. name .. " packages")
                run(options.packages)
            end
            if options.scion then scion(options, log, run) end
            log("== Check all Limine entries before restart")
            log(boot.run())
            prepare.save(copy .. "/complete", "\n")
            run("sync")
        end)
        if not ok then
            error(tostring(reason) .. "\nThe saved system is still on the drive. From another system run:"
                .. "\n  tam-image-update --undo " .. name .. " --apply"
                .. "\nFrom a system on USB, also name this drive: --drive, --size and --serial.", 0)
        end
        log("Restart into " .. name .. " and check it. Then run tam-image-update --accept --apply to remove the saved copy.")
    end)
end

return M
