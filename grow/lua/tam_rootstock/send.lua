-- image restore over the network: copy the images to the computer that owns
-- the drive, over SSH, and run the same restore there. A broken or interrupted
-- copy stops before anything on a drive is touched.
local drive = require("tam_rootstock.drive")
local source = require("tam_rootstock.source")
local pack = require("tam_rootstock.pack")
local prepare = require("tam_rootstock.prepare")
local luks = require("tam_rootstock.luks")
local quote = drive.quote
local M = {}

M.staging = "/var/tmp/tam-image-send"
-- What image restore takes, apart from the images themselves.
local passed = { "drive", "size", "serial", "hostname", "user", "cmdline", "swap", "timezone" }
local files = { { "ssh_key", "--ssh-key" }, { "root_ssh_key", "--root-ssh-key" },
    { "password_file", "--password-file" } }

function M.check(options)
    local target = options.target
    assert(target, "name the computer to write: --target root@HOST is missing")
    assert(target:match("^[%w_][%w._@:-]*$"), "--target needs a name like root@HOST")
    local staging = options.staging or M.staging
    assert(staging:match("^/[%w._/-]+$") and not (staging .. "/"):find("/../", 1, true),
        "--staging needs a plain absolute path")
    for _, field in ipairs({ "drive", "size", "serial" }) do
        assert(options[field], "name the drive exactly: --" .. field .. " is missing")
    end
    prepare.check_names(options)
    assert(options.encrypt or not options.passphrase_file, "--passphrase-file is only for --encrypt")
    assert(options.password_file or not options.passphrase_file,
        "image send with --passphrase-file cannot ask for passwords; add --password-file")
    return target, (staging:gsub("/+$", ""))
end

-- A shell command on this computer that runs one on the target. TAM_SSH
-- replaces "ssh", for a port or key of its own.
function M.remote(ssh, target, command, tty)
    return ssh .. (tty and " -t " or " ") .. quote(target) .. " " .. quote(command)
end

-- True when the file there is whole.
function M.arrived(folder, name)
    return ("cd %s && test -f %s && grep ' [ *]%s$' SHA256SUMS | sha256sum -c >/dev/null 2>&1")
        :format(quote(folder), quote(name), (name:gsub("%.", "\\.")))
end

-- The passphrase goes from its file through SSH to the restore there. It is
-- never copied to a drive or written in a command.
function M.restore_command(options, staging, images, apply)
    local words = { "sh " .. quote(staging .. "/bud/grow/start.sh") .. " image restore" }
    for _, field in ipairs(passed) do
        if options[field] then words[#words + 1] = "--" .. field .. " " .. quote(tostring(options[field])) end
    end
    if options.encrypt then words[#words + 1] = "--encrypt" end
    for _, info in ipairs(images) do
        words[#words + 1] = "--image " .. quote(staging .. "/images/" .. info.rootstock)
    end
    if apply then
        for _, file in ipairs(files) do
            if options[file[1]] then words[#words + 1] = file[2] .. " " .. quote(staging .. "/files/" .. file[1]) end
        end
        if options.passphrase_file then words[#words + 1] = "--passphrase-file -" end
        words[#words + 1] = "--apply"
    else
        words[#words + 1] = "--unchecked"
    end
    return table.concat(words, " ")
end

local function capture(command)
    local pipe = assert(io.popen(command))
    local text = pipe:read("a")
    return pipe:close() and (text:gsub("%s+$", "")) or nil
end

local function size(path)
    local file = assert(io.open(path, "rb"))
    local bytes = file:seek("end")
    file:close()
    return bytes
end

function M.run(options, log)
    local target, staging = M.check(options)
    local ssh = os.getenv("TAM_SSH") or "ssh"
    for _, file in ipairs(files) do
        if options[file[1]] then source.read(options[file[1]]) end
    end
    if options.passphrase_file then luks.read(options.passphrase_file) end
    local images = pack.read_images(options.images)
    if options.encrypt then pack.check_encrypt(images) end

    local function there(command) return M.remote(ssh, target, command) end
    local function must(command, why)
        assert(os.execute(command), why)
    end

    local facts = capture(there("id -u && cat /proc/sys/kernel/random/boot_id && uname -n"))
    local uid, boot, name = (facts or ""):match("^(%d+)\n([%x-]+)\n([^\n]+)$")
    assert(uid, "cannot log in to " .. target .. " over SSH. Nothing was changed.")
    assert(uid == "0", "log in as root: --target root@HOST")
    assert(boot ~= source.read("/proc/sys/kernel/random/boot_id"):gsub("%s+$", ""),
        target .. " is this computer; use image restore")

    local folders = {}
    for _, info in ipairs(images) do folders[#folders + 1] = quote(staging .. "/images/" .. info.rootstock) end
    must(there("umask 077 && mkdir -p " .. table.concat(folders, " ") .. " && rm -rf " .. quote(staging .. "/bud")
        .. " " .. quote(staging .. "/files") .. " && mkdir " .. quote(staging .. "/bud") .. " " .. quote(staging .. "/files")),
        "cannot make " .. staging .. " on " .. target)
    local bud = assert(options.bud)
    local help = prepare.bud_help(bud)
    local files = help:match("^docs/") and "grow " .. help or "grow"
    must("tar -C " .. quote(bud) .. " -cf - " .. files .. " | "
        .. there("tar --no-same-owner -C " .. quote(staging .. "/bud") .. " -xf -"),
        "cannot copy tam-bud to " .. target)

    local function put(from, to)
        must(there("cat >" .. quote(to .. ".part") .. " && mv " .. quote(to .. ".part") .. " " .. quote(to))
            .. " <" .. quote(from), "the copy stopped at " .. from
            .. ". Nothing on a drive was changed. Run the same command again.")
    end
    for _, info in ipairs(images) do
        for _, part in ipairs({ "info", "SHA256SUMS" }) do
            put(info.folder .. "/" .. part, staging .. "/images/" .. info.rootstock .. "/" .. part)
        end
    end

    log(("Computer %s answers as %s. Its drive:"):format(target, name))
    if not options.apply then
        must(there(M.restore_command(options, staging, images, false)), "the restore preview on " .. target .. " failed")
        log("The images were not copied. Add --apply to copy them and write the drive.")
        return
    end

    -- Every refusal restore can give without the images comes before the copy.
    must(there(M.restore_command(options, staging, images, false) .. " >/dev/null"),
        "the restore preview on " .. target .. " failed. Nothing on a drive was changed.")

    local started, sent = os.time(), 0
    for _, info in ipairs(images) do
        local folder = staging .. "/images/" .. info.rootstock
        for _, part in ipairs(pack.files) do
            if part ~= "info" and not os.execute(there(M.arrived(folder, part))) then
                local from = info.folder .. "/" .. part
                log(("== Copy %s %s (%.0f MB)"):format(info.rootstock, part, size(from) / 1e6))
                put(from, folder .. "/" .. part)
                sent = sent + size(from)
                must(there(M.arrived(folder, part)), part .. " did not arrive whole. Run the same command again.")
            end
        end
    end
    log(("Copied %.0f MB in %d s."):format(sent / 1e6, os.time() - started))

    for _, file in ipairs(files) do
        if options[file[1]] then put(options[file[1]], staging .. "/files/" .. file[1]) end
    end
    local restored = os.execute(M.remote(ssh, target, M.restore_command(options, staging, images, true),
        not options.password_file or options.encrypt and not options.passphrase_file)
        .. (options.passphrase_file and " <" .. quote(options.passphrase_file) or ""))
    os.execute(there("rm -rf " .. quote(staging .. "/files")))
    assert(restored, "the restore on " .. target .. " failed. The images are still in " .. staging
        .. " there, so running this again does not copy them twice.")
    must(there("rm -rf " .. quote(staging .. "/bud") .. " " .. quote(staging .. "/images")
        .. " && rmdir " .. quote(staging)), "the drive is written, but " .. staging .. " could not be removed")
end

return M
