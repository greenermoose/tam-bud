-- List drives, prepare one to hold Tamlinux, or grow Tamlinux on it. Started by grow/start.sh.
package.cpath = ""
package.path = assert(arg[0]:match("^(.*)/[^/]+$"), "run sh grow/start.sh") .. "/lua/?.lua"
local drive = require("tam_rootstock.drive")
local source = require("tam_rootstock.source")
local prepare = require("tam_rootstock.prepare")
local image = require("tam_rootstock.image")
local pack = require("tam_rootstock.pack")
local send = require("tam_rootstock.send")
local tools = require("tam_rootstock.tools")
local luks = require("tam_rootstock.luks")
local replace = require("tam_rootstock.replace")

local usage = [[
sh grow/start.sh drives
sh grow/start.sh prepare --drive /dev/NAME --size BYTES --serial TEXT
    --hostname NAME --user NAME [--apply]
sh grow/start.sh grow --user NAME [--apply]
sh grow/start.sh image --drive /dev/NAME --size BYTES --serial TEXT
    --work FOLDER [--encrypt]
sh grow/start.sh image build --rootstock gentoo|arch|alpine|void --work FOLDER --out FOLDER
    [--local-packages FOLDER] [--ref REVISION] [--git-base URL] [--jobs N] [--apply]
sh grow/start.sh image restore --drive /dev/NAME --size BYTES --serial TEXT
    --image FOLDER [--image FOLDER ...] --hostname NAME --user NAME
    [--encrypt] [--apply]
sh grow/start.sh image send --target root@HOST [--staging FOLDER]
    --drive /dev/NAME --size BYTES --serial TEXT
    --image FOLDER [--image FOLDER ...] --hostname NAME --user NAME
    [--encrypt] [--apply]
sh grow/start.sh image replace --image FOLDER [--apply]
sh grow/start.sh image undo --rootstock NAME [--apply]
sh grow/start.sh image drop-old [--apply]
sh grow/start.sh image check-boot
tam-image-update [--rootstock] [--scion REVISION --user NAME]
    [--git-base URL] [--jobs N] [--apply]
tam-image-update --undo NAME [--apply]
tam-image-update --undo NAME --drive /dev/NAME --size BYTES --serial TEXT
    [--passphrase-file FILE] [--apply]
tam-image-update --accept [--apply]

Without --apply they check everything and show the plan. With --apply,
prepare ERASES that drive. Copy --drive, --size and --serial from the drives
list. Restart from the prepared drive, then use grow there.
image only shows the layout of a drive for all four rootstocks, and checks
the room to build it in. image build makes one rootstock with Tamlinux
already on it, and changes no drive. image restore ERASES a drive and writes
one image for each --image to it, up to one of each rootstock. An arch image needs --local-packages, holding the built
chromium-tamlinux and ibus-tamlinux packages (tamlinux packaging/arch).
image send is image restore over the network: it copies the images to the
computer --target names, over SSH, and restores them there onto its drive.
--drive, --size and --serial name a drive of that computer. --staging is a
folder there for the copy (default /var/tmp/tam-image-send).
image replace writes one system of the running computer's drive again, from
a new image, and leaves the drive's other systems alone. Run it from one of
those. It keeps the people, passwords, SSH host keys and home folders, and the
old system. Then start the new one: image drop-old there removes the old one.
If it does not work, image undo puts the old one back, from another system.
image check-boot checks the Limine entries of the systems on the drive and
free space on /efi without changing anything. It cannot guarantee a successful restart.
tam-image-update updates one running system from a shared Limine drive.
Choose --rootstock for distribution packages, --scion for Tamlinux, or both.
It saves the system and checks the whole menu before and after the update.
Restart into the updated system before using --accept. If it cannot start,
boot another system on the drive and run tam-image-update --undo NAME --apply.
Or start a system on a USB drive, and name the drive to repair as in the
drives list. It asks for the passphrase of an encrypted drive.
To update from your own mirrors, write /etc/tamlinux/mirrors with two lines:
  files=http://ADDRESS    a server holding distro/NAME folders
  git=git://ADDRESS       a Git server holding NAME.git repositories
The update then uses only these, and stops before any change if they do not
answer. TAM_MIRRORS=off ignores the file.
A Tamlinux update builds with the tam-bud that COMMIT pins, and keeps it in
/opt/tam-bud unless the one there is newer.

  --timezone AREA/CITY  time zone of a new system, such as Europe/Paris (default:
                        that of the computer doing the install)
  --cmdline TEXT        extra kernel settings
  --swap MB             swap size (default 4096)
  --ssh-key FILE        public key that may log in as the regular user
  --root-ssh-key FILE   public key that may log in as root
  --password-file FILE  lines of name:password, instead of asking
  --encrypt             for image restore and send: encrypt all but the boot
                        partition, which is then 8 GiB. Every start asks for
                        the passphrase
  --passphrase-file FILE  that passphrase, instead of asking; - reads it from
                        standard input

For grow:
  --ref REVISION        Tamlinux version (default origin/main)
  --jobs N              programs to compile at once
  --git-base URL        clone from URL/NAME.git (default: GitHub)
]]

local takes = { drive = 1, size = 1, serial = 1, hostname = 1, user = 1, cmdline = 1, swap = 1,
    ["ssh-key"] = 1, ["root-ssh-key"] = 1, ["password-file"] = 1, ["passphrase-file"] = 1, ref = 1, jobs = 1,
    ["git-base"] = 1, work = 1, out = 1, rootstock = 1, ["local-packages"] = 1,
    target = 1, staging = 1, timezone = 1 }

local function parse(argv, first)
    local options, index = { swap = 4096 }, first or 2
    while argv[index] do
        local name = argv[index]:match("^%-%-(.+)$")
        if name == "apply" or name == "help" or name == "unchecked" or name == "encrypt" then options[name] = true
        elseif name == "image" then
            index = index + 1
            options.images = options.images or {}
            local value = assert(argv[index], "--image needs a value")
            table.insert(options.images, value)
        elseif name and takes[name] then
            index = index + 1
            options[name:gsub("-", "_")] = assert(argv[index], "--" .. name .. " needs a value")
        else error("unknown option: " .. argv[index], 0) end
        index = index + 1
    end
    return options
end

-- Nobody may take a drive for encrypted that is not.
local function no_encrypt(options)
    assert(not options.encrypt and not options.passphrase_file,
        "--encrypt works with image restore and image send only")
end

local function drives()
    for _, item in ipairs(drive.list()) do
        print(("%s  %s  %.1f GB%s\n    --drive %s --size %d --serial '%s'\n    %s"):format(
            item.path, item.model, item.size / 1e9, item.usb and "  USB" or "",
            item.path, item.size, item.serial,
            #item.uses > 0 and "IN USE: " .. table.concat(item.uses, "; ")
                or item.partitions .. " partition(s), not in use"))
    end
end

local function sources(options)
    options.source = source.new(os.getenv("TAM_SOURCE_KIND"), os.getenv("TAM_SOURCE"), options.name,
        options.stock.official, function(command) assert(os.execute(command), "failed: " .. command) end)
end

local function grow_here()
    local grow = require("tam_rootstock.grow")
    local options = parse(arg)
    if options.help then io.write(usage); return end
    no_encrypt(options)
    options.name = os.getenv("TAM_STOCK")
    local imaged = options.name == "arch" or options.name == "alpine" or options.name == "void"
    assert(options.name == "gentoo" or (imaged and os.getenv("TAM_IMAGE")),
        "on a restored image use tam-image-update --scion REVISION --user NAME; otherwise run tam grow help")
    options.stock = require("tam_rootstock." .. options.name)
    options.repositories = grow.git_base(options.git_base)
    options.main = assert(arg[0]:match("^(.*)/[^/]+$")) .. "/main.lua"
    grow.check(options)
    assert(grow.installed(source.read("/proc/mounts")),
        "this is a live system; prepare a drive, restart from it, and run grow there")
    sources(options)
    print(grow.describe(options, options.stock))
    if not options.apply then print("Nothing was changed. Add --apply to do it."); return end
    local started = os.time()
    grow.run(options, print)
    print(("Done in %d min. Restart, log in as %s and run tam-desktop.")
        :format((os.time() - started + 59) // 60, options.user))
end

local function image_build()
    local options = parse(arg, 3)
    if options.help then io.write(usage); return end
    no_encrypt(options)
    options.name = os.getenv("TAM_STOCK")
    assert(options.name == options.rootstock,
        "build a " .. tostring(options.rootstock) .. " image on that system, not on " .. tostring(options.name))
    pack.check_build(options)
    options.stock = require("tam_rootstock." .. options.name)
    if options.git_base then options.git_base = require("tam_rootstock.grow").git_base(options.git_base) end
    options.bud = assert(arg[0]:match("^(.*)/grow/[^/]+$"), "run sh grow/start.sh")
    sources(options)
    print(pack.describe_build(options))
    if not options.apply then print("Nothing was changed. Add --apply to do it."); return end
    local started = os.time()
    pack.build(options, print)
    print(("Done in %d s. The image is in %s."):format(os.time() - started, options.out))
end

local function image_restore()
    local options = parse(arg, 3)
    if options.help then io.write(usage); return end
    options.name = os.getenv("TAM_STOCK")
    assert(not (options.apply and options.unchecked), "--unchecked is only for a preview")
    assert(options.encrypt or not options.passphrase_file, "--passphrase-file is only for --encrypt")
    local images = pack.read_images(options.images, options.unchecked)
    for _, info in ipairs(images) do info.stock = require("tam_rootstock." .. info.rootstock) end
    if options.encrypt then pack.check_encrypt(images) end
    prepare.check_names(options)
    for _, key in ipairs({ "ssh_key", "root_ssh_key", "password_file" }) do
        if options[key] then source.read(options[key]) end
    end
    local chosen = drive.select(drive.list(), options)
    options.swap = math.tointeger(tonumber(options.swap))
    local plan = image.layout(chosen, options.swap, options.encrypt)
    pack.check_room(plan, images)
    print(pack.describe_restore(chosen, plan, images, options))
    -- Standard input can be read once, so that one waits for the restore.
    local path = options.passphrase_file
    if path and path ~= "-" then luks.read(path) end
    local missing = tools.missing(pack.needs(options))
    if #missing > 0 then
        print("Missing here, and needed to write: " .. table.concat(missing, " ")
            .. ". --apply installs them first, which needs the package source.")
    end
    if not options.apply then print("Nothing was changed. Add --apply to do it."); return end
    options.bud = assert(arg[0]:match("^(.*)/grow/[^/]+$"), "run sh grow/start.sh")
    prepare.bud_help(options.bud)
    source.read(options.bud .. "/grow/update.sh")
    local started = os.time()
    pack.restore(options, images, print)
    print(("Done in %d s."):format(os.time() - started))
end

local function image_send()
    local options = parse(arg, 3)
    if options.help then io.write(usage); return end
    options.bud = assert(arg[0]:match("^(.*)/grow/[^/]+$"), "run sh grow/start.sh")
    send.run(options, print)
end

local function apply(options, work)
    if not options.apply then print("Nothing was changed. Add --apply to do it."); return false end
    local started = os.time()
    work()
    print(("Done in %d s."):format(os.time() - started))
    return true
end

local function image_replace()
    local options = parse(arg, 3)
    if options.help then io.write(usage); return end
    no_encrypt(options)
    assert(options.images, "name the folder holding the image: --image is missing")
    options.bud = assert(arg[0]:match("^(.*)/grow/[^/]+$"), "run sh grow/start.sh")
    local info, here, menu = replace.check(options)
    print(replace.describe(info, here))
    if apply(options, function() replace.replace(options, info, here, menu, print) end) then
        print(("Restart and choose %s. If it works, run there: sh /opt/tam-bud/grow/start.sh image drop-old --apply\n"
            .. "If not, start another system and run: sh /opt/tam-bud/grow/start.sh image undo --rootstock %s --apply")
            :format(info.stock.title, info.rootstock))
    end
end

local function image_undo()
    local options = parse(arg, 3)
    if options.help then io.write(usage); return end
    local here = replace.check_undo(options)
    print(("Put the old %s back, with the home folders as they are now, and remove the new one.")
        :format(options.rootstock))
    apply(options, function() replace.undo(options.rootstock, here, print) end)
end

local function image_drop()
    local options = parse(arg, 3)
    if options.help then io.write(usage); return end
    local here = replace.running()
    print(("Remove the old %s, which this one replaced. It cannot be put back afterwards."):format(here.name))
    apply(options, function() replace.drop(here, print) end)
end

local function image_plan()
    if arg[2] == "check-boot" then
        assert(not arg[3], "image check-boot takes no options")
        print(require("tam_rootstock.boot_check").run())
        return
    end
    if arg[2] == "replace" then return image_replace() end
    if arg[2] == "undo" then return image_undo() end
    if arg[2] == "drop-old" then return image_drop() end
    if arg[2] == "build" then return image_build() end
    if arg[2] == "restore" then return image_restore() end
    if arg[2] == "send" then return image_send() end
    local options = parse(arg)
    if options.help then io.write(usage); return end
    assert(not options.apply, "writing images is not built yet; leave out --apply to see the plan")
    -- The probe root is for tests, as in start.sh.
    print(image.preview(options, os.getenv("TAM_PROBE_ROOT")))
    print("Nothing was changed.")
end

local function main()
    if arg[1] == "image" then return image_plan() end
    if arg[1] == "update" then
        local update = require("tam_rootstock.update")
        local options = update.parse(arg)
        if options.help then io.write(usage); return end
        options.main = assert(arg[0]:match("^(.*)/[^/]+$")) .. "/main.lua"
        return update.run(options, print)
    end
    if arg[1] == "drives" then return drives() end
    if arg[1] == "grow" then return grow_here() end
    if arg[1] ~= "prepare" then io.write(usage); return end
    local options = parse(arg)
    if options.help then io.write(usage); return end
    no_encrypt(options)
    options.name = os.getenv("TAM_STOCK")
    assert(options.name == "gentoo", "preparing a drive works from the Gentoo live system so far, not "
        .. tostring(options.name))
    options.stock = require("tam_rootstock." .. options.name)
    prepare.check_names(options)
    for _, key in ipairs({ "ssh_key", "root_ssh_key", "password_file" }) do
        if options[key] then source.read(options[key]) end
    end
    sources(options)
    options.bud = assert(arg[0]:match("^(.*)/grow/[^/]+$"), "run sh grow/start.sh")
    local chosen = drive.select(drive.list(), options)
    options.swap = math.tointeger(tonumber(options.swap))
    drive.layout(chosen, options.swap)
    print(prepare.describe(chosen, options, options.stock))
    if not options.apply then print("Nothing was changed. Add --apply to do it."); return end
    local started = os.time()
    prepare.run(options, print)
    print(("Done in %d s. Restart from %s without the installer USB.\n"
        .. "Then log in as root and run: sh /opt/tam-bud/grow/start.sh grow --user %s --apply"):format(os.time() - started, chosen.path, options.user))
end

io.stdout:setvbuf("line")
local ok, reason = pcall(main)
if not ok then
    io.stderr:write("STOP: ", (tostring(reason):gsub("^[^\n]-%.lua:%d+: ", "")), "\n")
    os.exit(1)
end
