local T = require("tam_test")
local S = T.suite("First script on a bare system")

local function file(path, text)
    assert(os.execute("mkdir -p '" .. path:match("^(.*)/") .. "'"))
    local handle = assert(io.open(path, "wb"))
    handle:write(text)
    handle:close()
end

-- An unreachable proxy keeps the network probe off the real network.
local function start(root, before)
    local pipe = assert(io.popen(("http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9"
        .. " TAM_PROBE_ROOT='%s' %s sh grow/start.sh 2>&1"):format(root, before or "")))
    local text = pipe:read("a")
    return pipe:close() == true, text
end

S.test("each rootstock is recognized", function()
    for id, line in pairs({ arch = "ID=arch", alpine = "ID=alpine", void = 'ID="void"', gentoo = "ID='gentoo'" }) do
        T.with_tempdir(function(root)
            file(root .. "/etc/os-release", 'NAME="x"\n' .. line .. "\n")
            local ok, text = start(root)
            T.ok(ok, text)
            T.contains(text, "Running on: " .. id)
            T.contains(text, "Files from: nowhere yet")
        end)
    end
end)

S.test("another system is refused", function()
    T.with_tempdir(function(root)
        file(root .. "/etc/os-release", "ID=debian\n")
        local ok, text = start(root)
        T.ok(not ok)
        T.contains(text, "not Arch, Alpine, Void or Gentoo")
    end)
end)

S.test("a mounted folder for this rootstock is found before the network", function()
    T.with_tempdir(function(root)
        file(root .. "/etc/gentoo-release", "Gentoo\n")
        file(root .. "/mnt/wrong/distro/arch/x", "")
        file(root .. "/mnt/usb/distro/gentoo/x", "")
        local _, text = start(root)
        T.contains(text, "Files from: " .. root .. "/mnt/usb (USB drive or folder)")
        T.not_contains(text, "nowhere")
    end)
end)

S.test("a warning from mount stays out of the USB folder's name", function()
    T.with_tempdir(function(root)
        file(root .. "/etc/gentoo-release", "Gentoo\n")
        file(root .. "/proc/partitions", "major minor  #blocks  name\n\n   8        3  1 sda3\n   8       17  1 sdb1\n")
        file(root .. "/proc/mounts", "")
        for _, name in ipairs({ "sda3", "sdb1" }) do
            file(root .. "/devices/usb2/" .. name .. "/partition", "1\n")
            assert(os.execute(("mkdir -p '%s/sys/class/block' && ln -s '%s/devices/usb2/%s' '%s/sys/class/block/%s'")
                :format(root, root, name, root, name)))
        end
        -- sda3 needs its journal replayed: mount says so on standard output.
        file(root .. "/bin/mount", ([[#!/bin/sh
case "$2 $5" in
    "ext4 /dev/sda3") echo "mount warning: would change RO state"; exit 32 ;;
    "vfat /dev/sdb1") echo "mounted read-only"; mkdir -p "$6/distro/gentoo" ;;
    *) exit 32 ;;
esac
]]))
        file(root .. "/bin/id", "#!/bin/sh\necho 0\n")
        assert(os.execute(("chmod 755 '%s/bin/mount' '%s/bin/id'"):format(root, root)))
        local _, text = start(root, ("PATH='%s/bin':\"$PATH\""):format(root))
        T.contains(text, "Files from: " .. root .. "/run/tam-source (USB drive or folder)")
        T.not_contains(text, "warning")
    end)
end)

S.test("a chosen source is used, and must fit", function()
    T.with_tempdir(function(root)
        file(root .. "/etc/os-release", "ID=void\n")
        local ok, text = start(root, "TAM_SOURCE=http://10.0.2.2:1")
        T.ok(ok, text)
        T.contains(text, "Files from: http://10.0.2.2:1 (you chose it)")
        ok, text = start(root, "TAM_SOURCE=" .. root)
        T.ok(not ok)
        T.contains(text, "no distro/void folder")
    end)
end)

S.test("an update takes its sources from the mirrors file", function()
    T.with_tempdir(function(root)
        file(root .. "/etc/os-release", "ID=void\n")
        file(root .. "/etc/tamlinux/mirrors", "files=http://10.0.2.2:1\ngit=git://10.0.2.2:2\n")
        local function update(before)
            local pipe = assert(io.popen(("TAM_PROBE_ROOT='%s' %s sh grow/start.sh update --scion x 2>&1")
                :format(root, before or "")))
            local text = pipe:read("a")
            pipe:close()
            return text
        end
        T.contains(update(), "Files from: http://10.0.2.2:1 (you chose it)")
        T.contains(update("TAM_SOURCE=http://10.0.2.3:1"), "Files from: http://10.0.2.3:1")
        T.contains(update("TAM_MIRRORS=off"), "the sites this system is set to use")
        file(root .. "/etc/tamlinux/mirrors", "files=http://10.0.2.2:1\n")
        T.contains(update(), "needs a files= line and a git= line")
    end)
end)

S.test("Gentoo gets Lua from the chosen source", function()
    T.with_tempdir(function(root)
        file(root .. "/etc/gentoo-release", "Gentoo\n")
        file(root .. "/usb/distro/gentoo/x", "")
        -- A system with no Lua, and an emerge that only says what it was given.
        file(root .. "/bin/emerge", '#!/bin/sh\necho "MIRRORS=$GENTOO_MIRRORS"\n')
        -- unshare -m sh -c LINE SITE emerge...: say the site, run the command.
        file(root .. "/bin/unshare", '#!/bin/sh\necho "BINHOST=$5"\nshift 5\nexec "$@"\n')
        file(root .. "/bin/id", "#!/bin/sh\necho 0\n")
        assert(os.execute(("chmod 755 '%s/bin/emerge' '%s/bin/id' '%s/bin/unshare' && for t in sh sed tr head dirname readlink;"
            .. " do ln -s \"$(command -v $t)\" '%s/bin/'; done"):format(root, root, root, root)))
        local function lua_from(place)
            local pipe = assert(io.popen(("TAM_SOURCE='%s' TAM_PROBE_ROOT='%s' PATH='%s/bin' sh grow/start.sh drives 2>&1")
                :format(place, root, root)))
            local text = pipe:read("a")
            pipe:close()
            T.contains(text, "Lua was installed but does not run")
            return text
        end
        local folder = root .. "/usb/distro/gentoo"
        local text = lua_from(root .. "/usb/")
        T.contains(text, "BINHOST=file://" .. folder .. "/releases/amd64/binpackages/23.0/x86-64\n")
        T.contains(text, "MIRRORS=" .. folder .. "/distfiles https://distfiles.gentoo.org\n")
        text = lua_from("http://10.0.2.2:1")
        T.contains(text, "BINHOST=http://10.0.2.2:1/distro/gentoo/releases/amd64/binpackages/23.0/x86-64\n")
        T.contains(text, "MIRRORS=http://10.0.2.2:1/distro/gentoo https://distfiles.gentoo.org\n")
    end)
end)

return S
