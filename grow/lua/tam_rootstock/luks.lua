-- The encrypted partition of a drive that holds several rootstocks. Its
-- passphrase goes only through standard input: never into a command, where
-- other programs could read it, and never into a log.
local drive = require("tam_rootstock.drive")
local M = {}

M.tool = "cryptsetup"
-- Not the name a started system gives it, so that an encrypted system can
-- write another drive.
M.name = "tam-restore"
M.device = "/dev/mapper/" .. M.name
-- Room cryptsetup keeps in front of the encrypted data.
M.header = 16 * 1024 * 1024
-- MiB needed to try a passphrase. cryptsetup would use up to 1 GiB, which a
-- computer with 2 GiB may not have while it starts.
M.memory = 512

-- cryptsetup takes 512 characters at most when it asks. Every keyboard layout
-- a system may start with has the plain ASCII letters.
function M.check(passphrase)
    assert(#passphrase >= 8, "the passphrase needs 8 characters or more")
    assert(#passphrase <= 512, "the passphrase needs 512 characters or fewer")
    assert(not passphrase:find("[^ -~]"),
        "the passphrase needs plain letters, digits, spaces and signs, on one line")
    return passphrase
end

-- "-" is standard input. A last line end is not part of the passphrase.
function M.read(path)
    local file = path == "-" and io.stdin or assert(io.open(path, "rb"))
    local text = file:read("a")
    if path ~= "-" then file:close() end
    return M.check((text:gsub("\r?\n$", "")))
end

local prompt = [[
{ exec 3</dev/tty 4>/dev/tty; } 2>/dev/null || exit 1
saved=$(stty -g <&3) || exit 1
trap 'stty "$saved" <&3' EXIT
trap 'exit 130' INT TERM HUP
stty -echo <&3
printf '%s' "$0" >&4
IFS= read -r line <&3 || exit 1
echo >&4
printf '%s' "$line"
]]

local function hidden(text)
    local pipe = assert(io.popen("sh -c " .. drive.quote(prompt) .. " " .. drive.quote(text)))
    local line = pipe:read("a")
    assert(pipe:close(), "no passphrase was typed. Without a terminal, use --passphrase-file")
    return line
end

-- Ask twice, before anything is erased.
function M.ask(log, ask)
    ask = ask or hidden
    for _ = 1, 5 do
        local first = ask("Passphrase for the encrypted drive: ")
        local ok, reason = pcall(M.check, first)
        if not ok then log((tostring(reason):gsub("^[^\n]-%.lua:%d+: ", "")))
        elseif ask("The same passphrase again: ") == first then return first
        else log("The two were not the same.") end
    end
    error("no passphrase was set. Nothing was changed.", 0)
end

-- Open a drive that is encrypted already. try(passphrase) says if it opened.
function M.unlock(try, log, ask)
    ask = ask or hidden
    for _ = 1, 5 do
        if try(ask("Passphrase of the encrypted drive: ")) then return end
        log("That did not open the drive.")
    end
    error("the drive was not opened. Nothing was changed.", 0)
end

-- Before the drive is erased: can this computer open an encrypted one?
function M.ready(run)
    run("modprobe -a dm_mod dm_crypt && test -e /dev/mapper/control")
    assert(not os.execute("test -e " .. M.device), M.device .. " is left from an earlier restore."
        .. " Close it with: cryptsetup close " .. M.name)
end

function M.format(partition, passphrase, run)
    run(("cryptsetup luksFormat -q --type luks2 --pbkdf argon2id --pbkdf-memory %d --key-file - %s")
        :format(M.memory * 1024, partition), passphrase)
end

function M.open(partition, passphrase, run)
    run(("cryptsetup open --type luks2 --key-file - %s %s"):format(partition, M.name), passphrase)
    return M.device
end

function M.close(run) run("cryptsetup close " .. M.name) end

-- After a failure, when it may or may not be open.
function M.abandon()
    os.execute("test ! -e " .. M.device .. " || cryptsetup close " .. M.name)
end

return M
