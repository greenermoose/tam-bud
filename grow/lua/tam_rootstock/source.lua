-- Get files from a USB folder, a local mirror or the distribution's own site.
local quote = require("tam_rootstock.drive").quote
local M = {}

-- Folders and mirrors keep each distribution under distro/NAME.
function M.new(kind, location, stock, official, run)
    assert(kind == "usb" or kind == "network", "no source of files: insert the USB drive or connect a network")
    local base = official
    if location and location ~= "" then base = location:gsub("/+$", "") .. "/distro/" .. stock end
    local self = { kind = kind, base = base, official = base == official }

    function self.url(path)
        return (kind == "usb" and "file://" or "") .. base .. "/" .. path
    end
    function self.exists(path)
        return os.execute("curl -fsIL --connect-timeout 15 " .. quote(self.url(path)) .. " >/dev/null 2>&1") == true
    end
    function self.get(path, target)
        run("curl -fL --retry 3 --connect-timeout 15 -sS -o " .. quote(target) .. " " .. quote(self.url(path)))
        return target
    end
    return self
end

-- Where Portage finds source files, for GENTOO_MIRRORS. It adds /distfiles to
-- a web address. It reads a folder only when given as a plain path, and then
-- wants the distfiles folder itself: file:// would go to wget and fail.
function M.portage_mirror(base)
    local folder = base:match("^file://(/.-)/*$")
    return folder and folder .. "/distfiles" or base
end

-- Run emerge with one site for prebuilt packages: a chosen mirror or USB
-- folder. Portage merges every site it knows and takes the newest build, so
-- with Gentoo's own site in its settings it would pass over the chosen one.
-- The settings are replaced only for this command, in a private mount.
-- grow/start.sh has the same line, because it runs before there is a Lua.
M.portage_only = [[mkdir -p /etc/portage/binrepos.conf && mount -t tmpfs none /etc/portage/binrepos.conf && printf "[chosen]\nsync-uri = %s\nverify-signature = true\n" "$0" >/etc/portage/binrepos.conf/chosen.conf && exec "$@"]]

-- The words to put in front of emerge. packages is the site's folder that
-- holds the Packages index.
function M.portage_from(packages)
    return { "/usr/bin/unshare", "-m", "/bin/sh", "-c", M.portage_only, packages }
end

-- The same for pacman, apk and XBPS: one file names the distribution's site,
-- so put another over it for this command only, in a private mount. Package
-- signatures are checked as before, and repositories set up elsewhere stay.
M.site_only = [[f=$(mktemp) && printf %s "$1" >"$f" && chmod 644 "$f" && mount --bind "$f" "$0" && rm "$f" && shift && exec "$@"]]

-- The words to put in front of a package command, to use the site at base.
function M.site_from(stock, base, exists)
    exists = exists or function(path) return os.execute("test -f " .. quote(path)) == true end
    for _, path in ipairs(stock.server_files) do
        if exists(path) then
            return { "/usr/bin/unshare", "-m", "/bin/sh", "-c", M.site_only, path, (stock.mirror or stock.server)(base) }
        end
    end
    error("cannot use " .. base .. ": there is no " .. table.concat(stock.server_files, " or "), 0)
end

function M.read(path)
    local file = assert(io.open(path, "rb"))
    local text = file:read("a")
    file:close()
    return text
end

function M.digest(kind, path)
    local pipe = assert(io.popen(kind .. "sum " .. quote(path)))
    local value = (pipe:read("a") or ""):match("^\\?(%x+)")
    pipe:close()
    return assert(value, "cannot read " .. path)
end

function M.check(kind, path, expected)
    local actual = M.digest(kind, path)
    assert(actual == expected:lower(), ("%s is damaged or changed: %s is %s, expected %s")
        :format(path, kind, actual, expected))
end

-- The text covered by a clear signature. Verify the file before using it.
function M.signed_text(text)
    local body = text:match("%-%-%-%-%-BEGIN PGP SIGNED MESSAGE%-%-%-%-%-\r?\n.-\r?\n\r?\n(.-)\r?\n%-%-%-%-%-BEGIN PGP SIGNATURE")
    return assert(body, "no signed text found")
end

return M
