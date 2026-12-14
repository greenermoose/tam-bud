-- Serve local HTTP package mirror and Git daemon from transient systemd user units on an idol host.
local ffi = require("ffi")
local fs = require("tam.posix")
local proc = require("tam.proc")

local M = {}

M.http_unit = "tam-grow-http.service"
M.git_unit = "tam-grow-git.service"
M.default_http_port = 8079
M.default_git_port = 19418
M.target_git_port = 9418
M.git_daemon_bin = "/usr/lib/git-core/git-daemon"

ffi.cdef[[
struct tam_grow_sockaddr_in {
    uint16_t sin_family;
    uint16_t sin_port;
    uint32_t sin_addr;
    unsigned char sin_zero[8];
};
int socket(int domain, int type, int protocol);
int setsockopt(int sockfd, int level, int optname, const void *optval, uint32_t optlen);
int bind(int sockfd, const void *addr, uint32_t addrlen);
int listen(int sockfd, int backlog);
int accept(int sockfd, void *addr, uint32_t *addrlen);
long recv(int sockfd, void *buf, size_t len, int flags);
long send(int sockfd, const void *buf, size_t len, int flags);
uint16_t htons(uint16_t hostshort);
uint32_t htonl(uint32_t hostlong);
]]

local C = ffi.C
local AF_INET = 2
local SOCK_STREAM = 1
local SOL_SOCKET = 1
local SO_REUSEADDR = 2
local INADDR_LOOPBACK = 0x7f000001

local function trim(text)
    return (tostring(text or ""):match("^%s*(.-)%s*$"))
end

local function base_env()
    return {
        PATH = "/usr/bin:/bin",
        LC_ALL = "C.UTF-8",
        XDG_RUNTIME_DIR = os.getenv("XDG_RUNTIME_DIR") or ("/run/user/" .. tostring(C.geteuid())),
        DBUS_SESSION_BUS_ADDRESS = os.getenv("DBUS_SESSION_BUS_ADDRESS"),
    }
end

local function send_all(fd, data)
    local offset = 0
    local len = #data
    local ptr = ffi.cast("const char *", data)
    while offset < len do
        local n = tonumber(C.send(fd, ptr + offset, len - offset, 0))
        if n <= 0 then return false end
        offset = offset + n
    end
    return true
end

local function send_response(fd, status, body, content_type)
    body = body or ""
    local header = ("HTTP/1.0 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n")
        :format(status, content_type or "text/plain; charset=utf-8", #body)
    send_all(fd, header .. body)
end

-- Resolve a requested URL path under root without permitting traversal.
function M.resolve_http_path(root, url_path)
    local clean = (url_path or ""):match("^([^?#]*)") or ""
    if clean:find("%z", 1, true) or clean:find("..", 1, true) then
        return nil, "403 Forbidden"
    end
    local name = clean:match("^/pkg/([^/]+)$")
    if not name or name == "" or name == "." or name == ".." then
        return nil, "404 Not Found"
    end
    local candidate = fs.join(root, "pkg/" .. name)
    if not fs.is_file(candidate) then
        candidate = fs.join(root, name)
    end
    if not fs.is_file(candidate) then
        return nil, "404 Not Found"
    end
    return candidate, nil
end

local function handle_client(fd, root)
    local buf = ffi.new("char[4096]")
    local n = tonumber(C.recv(fd, buf, 4095, 0))
    if n <= 0 then return end
    local req = ffi.string(buf, n)
    local method, target = req:match("^(%u+)%s+(%S+)%s+HTTP/")
    if not method or not target then
        send_response(fd, "400 Bad Request", "bad request\n")
        return
    end
    if method ~= "GET" and method ~= "HEAD" then
        send_response(fd, "405 Method Not Allowed", "method not allowed\n")
        return
    end
    local filepath, err_status = M.resolve_http_path(root, target)
    if not filepath then
        send_response(fd, err_status, err_status .. "\n")
        return
    end
    local info = fs.stat(filepath)
    if not info or not info.is_file then
        send_response(fd, "404 Not Found", "not found\n")
        return
    end
    local header = ("HTTP/1.0 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: %d\r\nConnection: close\r\n\r\n")
        :format(info.size)
    if not send_all(fd, header) or method == "HEAD" then return end
    local fh = io.open(filepath, "rb")
    if not fh then return end
    while true do
        local chunk = fh:read(65536)
        if not chunk or #chunk == 0 then break end
        if not send_all(fd, chunk) then break end
    end
    fh:close()
end

function M.serve_http(root, port, max_requests)
    port = tonumber(port) or M.default_http_port
    local srv = C.socket(AF_INET, SOCK_STREAM, 0)
    assert(srv >= 0, "socket() failed: " .. fs.strerror())
    local one = ffi.new("int[1]", 1)
    C.setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, one, ffi.sizeof(one))
    local addr = ffi.new("struct tam_grow_sockaddr_in")
    addr.sin_family = AF_INET
    addr.sin_port = C.htons(port)
    addr.sin_addr = C.htonl(INADDR_LOOPBACK)
    if C.bind(srv, addr, ffi.sizeof(addr)) ~= 0 then
        local err = fs.strerror()
        C.close(srv)
        error(("bind 127.0.0.1:%d failed: %s"):format(port, err), 0)
    end
    if C.listen(srv, 16) ~= 0 then
        local err = fs.strerror()
        C.close(srv)
        error("listen() failed: " .. err, 0)
    end
    local handled = 0
    while not max_requests or handled < max_requests do
        local client = C.accept(srv, nil, nil)
        if client >= 0 then
            pcall(handle_client, client, root)
            C.close(client)
            handled = handled + 1
        end
    end
    C.close(srv)
end

local function runtime_dir()
    local base = os.getenv("XDG_RUNTIME_DIR") or "/tmp"
    return fs.join(base, "tam-grow-serve")
end

local function prepare_pkg_root(pkg_cache, sync_db)
    local dir = runtime_dir()
    local pkg_dir = fs.join(dir, "pkg")
    if fs.lexists(pkg_dir) then assert(fs.rmtree(pkg_dir)) end
    assert(fs.makedirs(pkg_dir))
    if fs.is_dir(sync_db) then
        for _, name in ipairs(assert(fs.listdir(sync_db))) do
            if name:sub(-3) == ".db" or name:sub(-6) == ".files" then
                fs.symlink(fs.join(sync_db, name), fs.join(pkg_dir, name))
            end
        end
    end
    if fs.is_dir(pkg_cache) then
        for _, name in ipairs(assert(fs.listdir(pkg_cache))) do
            if name:find("%.pkg%.tar") then
                fs.symlink(fs.join(pkg_cache, name), fs.join(pkg_dir, name))
            end
        end
    end
    return dir
end

function M.unit_state(unit)
    local res = proc.run({ "/usr/bin/systemctl", "--user", "is-active", unit },
        { env = base_env(), capture = true })
    return trim(res.stdout) ~= "" and trim(res.stdout) or "inactive"
end

function M.start(opts)
    local repos_dir = assert(fs.realpath(opts.repos or "."), "repos directory does not exist")
    local pkg_cache = opts.pkg_cache or "/var/cache/pacman/pkg"
    local sync_db = opts.sync_db or "/var/lib/pacman/sync"
    local http_port = tonumber(opts.http_port) or M.default_http_port
    local git_port = tonumber(opts.git_port) or M.default_git_port
    local script = assert(opts.script, "Grow script path is required")
    assert(fs.is_file(M.git_daemon_bin), "git-daemon binary not found at " .. M.git_daemon_bin)

    M.stop()
    local root = prepare_pkg_root(pkg_cache, sync_db)

    local http_res = proc.run({
        "/usr/bin/systemd-run", "--user", "--collect",
        "--unit=" .. M.http_unit,
        "--description=Tamlinux Grow local HTTP package mirror",
        "/usr/bin/luajit", "-E", script, "serve-http",
        "--root", root, "--http-port", tostring(http_port),
    }, { env = base_env(), capture = true })
    assert(http_res.code == 0, "failed to start " .. M.http_unit .. ": " .. trim(http_res.stderr))

    local git_res = proc.run({
        "/usr/bin/systemd-run", "--user", "--collect",
        "--unit=" .. M.git_unit,
        "--description=Tamlinux Grow local Git daemon",
        M.git_daemon_bin, "--reuseaddr",
        "--listen=127.0.0.1", "--port=" .. tostring(git_port),
        "--base-path=" .. repos_dir, "--export-all",
    }, { env = base_env(), capture = true })
    if git_res.code ~= 0 then
        M.stop()
        error("failed to start " .. M.git_unit .. ": " .. trim(git_res.stderr), 0)
    end

    return {
        http_unit = M.http_unit,
        git_unit = M.git_unit,
        http_port = http_port,
        git_port = git_port,
        target_git_port = M.target_git_port,
        ssh_command = ("ssh -R 127.0.0.1:%d:127.0.0.1:%d -R 127.0.0.1:%d:127.0.0.1:%d -o ExitOnForwardFailure=yes <user@target>")
            :format(http_port, http_port, M.target_git_port, git_port),
    }
end

function M.stop()
    proc.run({ "/usr/bin/systemctl", "--user", "stop", M.http_unit, M.git_unit },
        { env = base_env(), capture = true })
    local dir = runtime_dir()
    if fs.lexists(dir) then fs.rmtree(dir) end
    return {
        http_state = M.unit_state(M.http_unit),
        git_state = M.unit_state(M.git_unit),
    }
end

function M.status()
    return {
        http_unit = M.http_unit,
        http_state = M.unit_state(M.http_unit),
        git_unit = M.git_unit,
        git_state = M.unit_state(M.git_unit),
    }
end

return M
