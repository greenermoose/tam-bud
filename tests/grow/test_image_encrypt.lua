local T = require("tam_test")
package.path = "grow/lua/?.lua;../libtam/lua/?.lua;" .. (os.getenv("HOME") or "")
    .. "/.local/share/tamlinux/lua/?.lua;/usr/share/tamlinux/lua/?.lua;" .. package.path
local image = require("tam_rootstock.image")
local luks = require("tam_rootstock.luks")
local pack = require("tam_rootstock.pack")
local send = require("tam_rootstock.send")
local S = T.suite("Encrypted drives")

local GiB = 1024 ^ 3 // 1
local disk = 500107862016
local secret = "correct horse 42"

local function file(path, text)
    assert(os.execute("mkdir -p '" .. path:match("^(.*)/") .. "'"))
    local handle = assert(io.open(path, "wb"))
    handle:write(text)
    handle:close()
end

local function fails(wanted, ...)
    local ok, reason = pcall(...)
    T.ok(not ok, "expected a refusal: " .. wanted)
    T.contains(tostring(reason), wanted)
    T.not_contains(tostring(reason), secret)
end

local function output(command, input)
    local name = os.tmpname()
    local pipe = assert(io.popen("{ " .. command .. "; } >" .. name .. " 2>&1", "w"))
    pipe:write(input or "")
    local ok = pipe:close() == true
    local handle = assert(io.open(name, "rb"))
    local text = handle:read("a")
    handle:close()
    os.remove(name)
    return text, ok
end

local function stock(name) return require("tam_rootstock." .. name) end

S.test("an encrypted drive has a larger boot partition and room for the header", function()
    local plan = image.layout({ path = "/dev/sda", size = disk }, image.swap, true)
    T.eq(plan.partitions, 'label: gpt\nsize=8192M, type=U, name="TAM_BOOT"\ntype=L, name="TAM_ROOTS"\n')
    T.eq(plan.shared, disk - 8 * GiB - 18 * 1024 * 1024)
    local open = image.layout({ path = "/dev/sda", size = disk }, image.swap)
    T.eq(open.boot, 4 * GiB)
    T.eq(open.encrypt, nil)
end)

S.test("each system is told how to unlock the drive, and only an encrypted one", function()
    local images = {}
    for _, name in ipairs(image.rootstocks) do images[#images + 1] = { rootstock = name, stock = stock(name) } end
    local menu = pack.menu_config(images, "r-uuid", "quiet", "l-uuid")
    for _, wanted in ipairs({
        "root=UUID=r-uuid rootflags=subvol=@arch ro noresume cryptdevice=UUID=l-uuid:tam-roots quiet\n",
        "subvol=@alpine ro noresume cryptroot=UUID=l-uuid cryptdm=tam-roots modules=",
        "subvol=@void ro noresume rd.luks.uuid=l-uuid rootfstype=btrfs quiet\n",
        "subvol=@gentoo ro noresume rd.luks.uuid=l-uuid quiet\n",
    }) do T.contains(menu, wanted) end
    local open = pack.menu_config(images, "r-uuid", "quiet")
    T.not_contains(open, "crypt")
    T.not_contains(open, "luks")
    T.contains(open, "subvol=@arch ro noresume quiet\n")
end)

S.test("a kernel update keeps the unlock settings", function()
    T.with_tempdir(function(root)
        local entry = pack.menu_config({ { rootstock = "arch", stock = stock("arch") } }, "r-uuid", nil, "l-uuid")
        file(root .. "/efi/limine.conf", entry)
        file(root .. "/settings", "name=arch\nconf=" .. root .. "/efi/limine.conf\n")
        file(root .. "/boot/vmlinuz-7.0", string.rep("\0", 514) .. "HdrS")
        file(root .. "/boot/initramfs-7.0.img", "x")
        file(root .. "/modules/7.0/x", "x")
        T.ok(os.execute(("TAM_SETTINGS='%s/settings' TAM_BOOT='%s/boot' TAM_MODULES='%s/modules'"
            .. " sh grow/limine-menu.sh >/dev/null"):format(root, root, root)))
        local handle = assert(io.open(root .. "/efi/limine.conf"))
        T.contains(handle:read("a"), "cryptdevice=UUID=l-uuid:tam-roots")
        handle:close()
    end)
end)

S.test("every image can ask for the passphrase", function()
    T.contains(stock("arch").initcpio, " block encrypt filesystems ")
    T.contains(stock("alpine").mkinitfs, " cryptsetup ")
    T.contains(stock("void").dracut, 'add_dracutmodules+=" crypt "')
    for name, list in pairs({ arch = stock("arch").packages, alpine = stock("alpine").base, void = stock("void").base }) do
        T.contains(" " .. table.concat(list, " ") .. " ", " cryptsetup ", name)
    end
    T.contains(stock("gentoo").image_packages, "sys-fs/cryptsetup")
    fails("build that image again", pack.check_encrypt, { { folder = "/old" } })
    pack.check_encrypt({ { folder = "/new", unlocks = "luks2" } })
end)

S.test("a passphrase that could not be typed at the start is refused", function()
    T.eq(luks.check(secret), secret)
    fails("8 characters or more", luks.check, "short")
    fails("512 characters", luks.check, string.rep("x", 513))
    fails("plain letters", luks.check, "pass\nphrase")
    fails("plain letters", luks.check, "Pässword1")
    T.with_tempdir(function(folder)
        file(folder .. "/one", secret .. "\n")
        T.eq(luks.read(folder .. "/one"), secret)
        file(folder .. "/two", secret .. "\nmore\n")
        fails("on one line", luks.read, folder .. "/two")
    end)
end)

S.test("the passphrase is asked for until it is typed the same twice", function()
    local said, typed = {}, { "short", secret, "other one", secret, secret }
    local function ask() return table.remove(typed, 1) end
    T.eq(luks.ask(function(text) said[#said + 1] = text end, ask), secret)
    T.eq(#typed, 0)
    T.contains(table.concat(said, "\n"), "not the same")
    T.not_contains(table.concat(said, "\n"), secret)
    fails("Nothing was changed", luks.ask, function() end, function() return "short" end)
end)

S.test("the passphrase stays out of commands and the log", function()
    local commands, inputs = {}, {}
    local function run(command, input)
        commands[#commands + 1], inputs[#inputs + 1] = command, input
    end
    luks.format("/dev/sdz2", secret, run)
    T.eq(luks.open("/dev/sdz2", secret, run), "/dev/mapper/tam-restore")
    T.eq(inputs, { secret, secret })
    T.not_contains(table.concat(commands, "\n"), secret)
end)

-- cryptsetup needs no root for a container in a file, only for opening it.
S.test("the container opens with its passphrase and not with another", function()
    if not os.execute("command -v cryptsetup >/dev/null") then return end
    T.with_tempdir(function(folder)
        local path = folder .. "/drive"
        assert(os.execute("truncate -s 32M '" .. path .. "'"))
        -- Fewer rounds than on a real drive, to keep the test short.
        local function run(command, input)
            command = command:gsub("luksFormat", "luksFormat --iter-time 100")
            assert(select(2, output(command, input)), command)
        end
        luks.format(path, secret, run)
        local try = "cryptsetup open --test-passphrase --key-file - '" .. path .. "'"
        T.ok(select(2, output(try, secret)))
        T.ok(not select(2, output(try, "wrong passphrase")))
        local head = output("cryptsetup luksDump '" .. path .. "'")
        T.contains(head, "aes-xts-plain64")
        T.contains(head, "argon2id")
        local memory = tonumber(head:match("Memory:%s+(%d+)"))
        T.ok(memory <= luks.memory * 1024, "a passphrase needs " .. memory .. " KiB")
    end)
end)

local function options(extra)
    local found = { target = "root@target", drive = "/dev/sdz", size = "1000", serial = "AB",
        hostname = "host", user = "tester" }
    for key, value in pairs(extra or {}) do found[key] = value end
    return found
end

S.test("over the network the passphrase goes through SSH, not onto a drive", function()
    local images = { { rootstock = "arch" } }
    local chosen = options({ encrypt = true, passphrase_file = "/home/x/secret", password_file = "/home/x/pw" })
    send.check(chosen)
    local command = send.restore_command(chosen, "/s", images, true)
    T.contains(command, " --encrypt ")
    T.contains(command, " --passphrase-file - ")
    T.not_contains(command, "secret")
    local preview = send.restore_command(chosen, "/s", images, false)
    T.contains(preview, " --encrypt ")
    T.not_contains(preview, "passphrase")
    T.not_contains(send.restore_command(options(), "/s", images, true), "encrypt")
    fails("only for --encrypt", send.check, options({ passphrase_file = "/p", password_file = "/w" }))
    fails("add --password-file", send.check, options({ encrypt = true, passphrase_file = "/p" }))
end)

S.test("a command that cannot encrypt refuses --encrypt", function()
    local lua = (arg and arg[-1]) or "lua5.5"
    for _, command in ipairs({ "prepare", "grow", "image build" }) do
        local said, ok = output("TAM_STOCK=gentoo " .. lua .. " grow/drive.lua " .. command .. " --encrypt")
        T.ok(not ok, said)
        T.contains(said, "image restore and image send only")
    end
    local said, ok = output("TAM_STOCK=arch " .. lua .. " grow/drive.lua image restore --passphrase-file /p --image /none")
    T.ok(not ok, said)
    T.contains(said, "only for --encrypt")
end)

S.test("the passphrase is taken from the terminal without showing it", function()
    if not os.execute("command -v script >/dev/null") then return end
    T.with_tempdir(function(folder)
        file(folder .. "/ask.lua", 'package.path = "grow/lua/?.lua;" .. package.path\n'
            .. 'local got = require("tam_rootstock.luks").ask(print)\n'
            .. 'io.open("' .. folder .. '/got", "wb"):write(got)\n')
        -- The answers wait for each question, so none is typed while it still shows.
        file(folder .. "/answer", ([[
wait_for() { for i in $(seq 200); do sleep 0.05; grep -q "$1" log 2>/dev/null && return; done; exit 1; }
cd '%s' && exec 3<>in
wait_for Passphrase; echo '%s' >&3
wait_for again; echo '%s' >&3
wait_for 'Script done'
]]):format(folder, secret, secret))
        local lua = (arg and arg[-1]) or "lua5.5"
        local said = output(("mkfifo '%s/in' && { sh '%s/answer' >/dev/null 2>&1 & };"
            .. " timeout 12 script -q -f -c '%s %s/ask.lua' '%s/log' <'%s/in'; wait")
            :format(folder, folder, lua, folder, folder, folder))
        local handle = assert(io.open(folder .. "/got", "rb"), said)
        T.eq(handle:read("a"), secret)
        handle:close()
        handle = assert(io.open(folder .. "/log", "rb"))
        T.not_contains(handle:read("a"), secret)
        handle:close()
    end)
end)

return S
