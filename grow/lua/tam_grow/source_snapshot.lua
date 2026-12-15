-- Extract a pinned local Git tree into a new source directory.
local fs = require("tam.posix")
local proc = require("tam.proc")

local M = {}

local function checked(argv, env)
    return proc.run(argv, { env = env, capture = true, check = true }).stdout
end

local function check_links(directory, root, env)
    for _, name in ipairs(assert(fs.listdir(directory))) do
        local path = fs.join(directory, name)
        local entry = assert(fs.lstat(path), "Cannot inspect archived path: " .. path)
        if entry.is_dir then
            check_links(path, root, env)
        elseif entry.is_link then
            local link = assert(fs.readlink(path))
            assert(link:sub(1, 1) ~= "/", "Archive link is absolute: " .. path)
            local target = checked({ "/usr/bin/realpath", "-m", "--", path }, env):gsub("\n$", "")
            assert(target == root or target:sub(1, #root + 1) == root .. "/",
                "Archive link leaves the source tree: " .. path)
        else
            assert(entry.is_file, "Unsupported archived file type: " .. path)
        end
    end
end

function M.snapshot(repo, revision, target, env)
    assert(not revision:find("%z") and revision:sub(1, 1) ~= "-", "Invalid Git archive revision")
    local parent = fs.dirname(fs.abspath(target))
    assert(fs.makedirs(parent))
    local ok, err = fs.mkdir(target)
    assert(ok, target .. ": " .. fs.strerror(err))
    local scratch
    local success, detail = pcall(function()
        local root = assert(fs.realpath(target))
        -- A private index keeps the checkout from rewriting the source
        -- clone's own index, which other work in that clone relies on.
        scratch = assert(fs.mkdtemp(".grow-index-", parent))
        local git_env = {}
        for name, value in pairs(env or fs.environ()) do git_env[name] = value end
        git_env.GIT_INDEX_FILE = fs.join(scratch, "index")
        -- Git does not write through symlinks, and the target starts out
        -- empty. Check link targets too, including dangling links that
        -- later build commands might follow.
        checked({ "/usr/bin/git", "-C", repo, "--work-tree=" .. root,
            "checkout", "-f", revision, "--", "." }, git_env)
        check_links(root, root, env)
    end)
    if scratch then
        local removed, cleanup_error = fs.rmtree(scratch)
        if success and not removed then success, detail = false, cleanup_error end
    end
    if not success then
        fs.rmtree(target)
        error(detail, 0)
    end
end

return M
