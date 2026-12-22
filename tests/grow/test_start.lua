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

return S
