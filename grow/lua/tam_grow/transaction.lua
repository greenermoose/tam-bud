-- Install and recover immutable cultivar generations.
local bit = require("bit")
local ffi = require("ffi")
local fs = require("tam.posix")
local json = require("tam.json")
local proc = require("tam.proc")
local sha256 = require("tam.sha256")
local files = require("tam_grow.files")
local manifest = require("tam_grow.manifest")
local preflight = require("tam_grow.preflight")

local M = {}
local C = ffi.C
local payload = manifest.payload_current
local state_path = "var/lib/tamlinux"
local public_write = tonumber("022", 8)
local links = {
    { "usr/bin/tam", "/" .. payload .. "/bin/tam" },
    { "usr/bin/tam-go", "/" .. payload .. "/bin/tam-go" },
    { "usr/bin/tam-grow", "/" .. payload .. "/bin/tam-grow" },
    { "usr/bin/tam-wipe", "/" .. payload .. "/bin/tam-wipe" },
    { "usr/bin/tamlinux", "/" .. payload .. "/bin" },
    { "usr/share/doc/tamlinux", "/" .. payload .. "/share/doc" },
}
M.cultivar_links = links
local packaged_shell = "/usr/bin/tamlinux/tam-clam"
local deferred = { sync = false }
local new_file = { sync = false, direct = true }

local function sorted_keys(map, other)
    local keys = {}
    for key in pairs(map) do keys[#keys + 1] = key end
    for key in pairs(other or {}) do
        if map[key] == nil then keys[#keys + 1] = key end
    end
    table.sort(keys)
    return keys
end

local function identity(value)
    assert(type(value) == "string" and #value == 64 and value:match("^[a-f0-9]+$"),
        "invalid cultivar manifest digest")
    return value
end

local function optional_id(value)
    if value == nil or value == json.null then return nil end
    return identity(value)
end

local function same_entry(a, b)
    return (a == nil and b == nil) or (a ~= nil and b ~= nil and a[1] == b[1] and a[2] == b[2])
end

local function starts_with(text, prefix)
    return text:sub(1, #prefix) == prefix
end

function M.secure_directory(root, relative, create, sync)
    local current = root
    assert(not starts_with(relative, "/") and not relative:find("%z")
        and not ("/" .. relative .. "/"):find("/../", 1, true), "invalid system path: " .. relative)
    local uid = root == "/" and not create and 0 or tonumber(C.geteuid())
    for part in relative:gmatch("[^/]+") do
        if part ~= "." then
            current = fs.join(current, part)
            local info, err = fs.lstat(current)
            if not info and err == 2 then
                if not create then return end
                assert(fs.mkdir(current, files.directory))
                assert(fs.chmod(current, files.directory))
                if sync ~= false then files.sync_dir(fs.dirname(current)) end
                info = assert(fs.lstat(current))
            end
            assert(info and info.is_dir and info.uid == uid and bit.band(info.perm, public_write) == 0,
                "unsafe system directory: " .. current)
        end
    end
end

local function mkdir_public(path)
    if fs.is_dir(path) and not fs.is_link(path) then return end
    assert(not fs.lexists(path), "unsafe system directory: " .. path)
    mkdir_public(fs.dirname(path))
    assert(fs.mkdir(path, files.directory))
    assert(fs.chmod(path, files.directory))
end

local function sync_shells(root, present)
    local path = fs.join(root, "etc/shells")
    local info = fs.lstat(path)
    if not info or not info.is_file then return end
    local bytes = assert(fs.read_file(path))
    local original = bytes:sub(-1) == "\n" and bytes:sub(1, -2) or bytes
    local lines, found = {}, false
    if #bytes > 0 then
        for line in (original .. "\n"):gmatch("(.-)\r?\n") do
            if line ~= packaged_shell then lines[#lines + 1] = line else found = true end
        end
    end
    if present == found then return end
    if present then lines[#lines + 1] = packaged_shell end
    files.write(path, info.perm, #lines > 0 and table.concat(lines, "\n") .. "\n" or "")
end

-- BusyBox getty on Alpine reads only /etc/issue and knows no \S{...} codes.
-- Void and Gentoo use util-linux agetty, which expands \S{...} directly.
local welcome_path, profile_path = "usr/lib/issue.d/70-tamlinux.issue", "etc/profile.d/tamlinux.sh"
local alpine_issue = "^Welcome to Alpine Linux [%w._-]+\nKernel \\r on \\m %(\\l%)\n+$"
local void_issue = "^Void \\r %(\\n%) %(\\l%)\n+$"
local gentoo_issue = "^\n*This is \\n %(\\s \\m \\r%) \\t\n+$"
-- Alpine's message of the day. The login profile greets people instead.
local alpine_motd = [[
Welcome to Alpine!

The Alpine Wiki contains a large amount of how-to guides and general
information about administrating Alpine systems.
See <https://wiki.alpinelinux.org/>.

You can setup the system with the command: setup-alpine

You may change this message by editing /etc/motd.
]]

local function busybox_issue(text)
    local lines = {}
    for line in (text:gsub("\\S{PRETTY_NAME}", "Alpine Linux")):gmatch("([^\n]*)\n") do
        if not line:find("\\S{", 1, true) then lines[#lines + 1] = line end
    end
    return table.concat(lines, "\n") .. "\n"
end

-- The non-empty os-release fields agetty would show, read from the file agetty
-- reads first. Void's os-release has no BUILD_ID, for example.
local function os_release_fields(root)
    for _, name in ipairs({ "etc/os-release", "usr/lib/os-release" }) do
        local path = fs.join(root, name)
        local info = fs.lstat(path)
        if info and info.is_file then
            local fields = {}
            for line in assert(fs.read_file(path)):gmatch("[^\n]+") do
                local key, value = line:match("^([%w_]+)=(.*)$")
                if key then
                    value = value:match('^"(.*)"$') or value:match("^'(.*)'$") or value
                    if value ~= "" then fields[key] = true end
                end
            end
            return fields
        end
    end
    return {}
end

-- agetty prints an empty string for a missing \S{...} field, so drop each line
-- that names a field the rootstock lacks rather than show a blank value.
local function agetty_issue(text, root)
    local fields, lines = os_release_fields(root), {}
    for line in text:gmatch("([^\n]*)\n") do
        local keep = true
        for key in line:gmatch("\\S{([^}]*)}") do
            if not fields[key] then keep = false end
        end
        if keep then lines[#lines + 1] = line end
    end
    return table.concat(lines, "\n") .. "\n"
end

local console_texts = {
    {
        name = "issue",
        native = function(text, stock)
            if stock == "void-runit" then return text:find(void_issue) end
            if stock == "gentoo-openrc" then return text:find(gentoo_issue) end
            return text:find(alpine_issue)
        end,
        wanted = function(root, stock)
            local source = fs.join(root, welcome_path)
            if not fs.lexists(source) then return nil end
            local text = assert(fs.read_file(source))
            return (stock == "void-runit" or stock == "gentoo-openrc") and agetty_issue(text, root) or busybox_issue(text)
        end,
    },
    {
        name = "motd",
        only = "alpine-openrc",
        native = function(text) return text:gsub("\n+$", "\n") == alpine_motd end,
        wanted = function(root)
            local profile = fs.join(root, profile_path)
            return fs.lexists(profile) and assert(fs.read_file(profile)):find("/last_login", 1, true) and ""
        end,
    },
}

-- Replace only the rootstock's own text or a text written here, and record both
-- before writing so an interrupted switch can be finished or undone.
local function sync_console_text(root, state, present, kind, stock)
    if kind.only and kind.only ~= stock then return end
    local path, record_path = fs.join(root, "etc/" .. kind.name), fs.join(state, kind.name .. ".json")
    local record = files.read_json(record_path)
    local info = fs.lstat(path)
    local text = info and info.is_file and assert(fs.read_file(path))
    local ours = record and text and (text == record.welcome or text == record.before)
    local welcome = present and kind.wanted(root, stock)
    if welcome then
        if not text or not (ours or text == (record and record.original) or kind.native(text, stock)) then return end
        if text == welcome then return end
        files.write_json(record_path, { original = ours and record.original or text, before = text, welcome = welcome })
        files.write(path, info.perm, welcome)
        return
    end
    if ours then files.write(path, info.perm, record.original) end
    if record then assert(fs.unlink(record_path)) end
end

-- util-linux agetty prints /etc/issue and then the issue.d files, so on Void and
-- Gentoo the welcome copied to /etc/issue would show twice. An empty file of the
-- same name in /etc/issue.d hides the one under /usr/lib.
local function sync_welcome_mask(root, state, present, stock)
    if stock ~= "void-runit" and stock ~= "gentoo-openrc" then return end
    local path, record_path = fs.join(root, "etc/issue.d/70-tamlinux.issue"), fs.join(state, "issue-mask.json")
    if present and fs.lexists(fs.join(root, welcome_path)) then
        if fs.lexists(path) then return end
        files.write_json(record_path, { path = "etc/issue.d/70-tamlinux.issue" })
        mkdir_public(fs.dirname(path))
        files.write(path, files.data, "")
        return
    end
    if not files.read_json(record_path) then return end
    local info = fs.lstat(path)
    if info and info.is_file and assert(fs.read_file(path)) == "" then assert(fs.unlink(path)) end
    assert(fs.unlink(record_path))
end

local function split_files(all)
    local prefix = payload .. "/"
    local cultivar, integration = {}, {}
    for path, entry in pairs(all) do
        assert(manifest.allowed(path), "invalid destination: " .. path)
        if starts_with(path, prefix) then cultivar[path:sub(#prefix + 1)] = entry
        else integration[path] = entry end
    end
    return cultivar, integration
end

local Installation = {}
Installation.__index = Installation

function M.new(root, opts)
    local state = fs.join(root, state_path)
    local verbosity = opts and opts.verbosity
    if verbosity == nil then verbosity = 1 end
    local write = (opts and opts.write) or function(line)
        io.write(line .. "\n")
        io.flush()
    end
    return setmetatable({
        root = root, state = state, active = fs.join(state, "active.json"), pending = fs.join(state, "pending.json"),
        manifests = fs.join(state, "manifests"), integration = fs.join(state, "integration"),
        runtime = fs.join(root, payload), versions = fs.join(root, "usr/lib/tamlinux/versions"),
        verbosity = verbosity, write = write,
        proc_dir = (opts and opts.proc_dir) or (root == "/" and "/proc" or nil),
    }, Installation)
end

function Installation:log(level, msg)
    if self.verbosity >= level then
        self.write(msg)
    end
end

function Installation:manifest_path(digest)
    return fs.join(self.manifests, identity(digest) .. ".json")
end

function Installation:manifest(digest)
    return (digest and files.read_json(self:manifest_path(digest))) or { files = {} }
end

local function runtime_file_inventory(directory, progress_cb)
    local result = manifest.fingerprints(directory)
    if progress_cb then
        local count = 0
        for item in pairs(result) do
            count = count + 1
            progress_cb(item, count)
        end
    end
    return result
end

function Installation:verify_version(digest, directory)
    M.secure_directory(self.root, fs.relpath(directory, self.root))
    local expected = split_files(self:manifest(digest).files)
    assert(fs.is_dir(directory) and manifest.same_files(runtime_file_inventory(directory), expected),
        "cultivar tree differs from its recorded files: " .. directory)
end

function Installation:verify_retained(digest)
    local path = self:manifest_path(digest)
    local observed = manifest.fingerprint(path)
    assert(observed and observed[2] == digest, "retained manifest missing or modified: " .. path)
    local receipt = self:manifest(digest)
    local cultivar, integration = split_files(receipt.files)
    if next(cultivar) then self:verify_version(digest, fs.join(self.versions, digest)) end
    for relative, expected in pairs(integration) do
        local target = fs.join(self.integration, digest, relative)
        assert(same_entry(manifest.fingerprint(target), expected), "retained integration file differs: " .. target)
    end
    return receipt
end

function Installation:runtime_id(digest)
    if not digest then return nil end
    local cultivar = split_files(self:manifest(digest).files)
    if next(cultivar) then return digest end
end

function Installation:check_runtime(old, new, resuming)
    local parent = fs.dirname(self.runtime)
    M.secure_directory(self.root, fs.relpath(parent, self.root))
    local target = fs.is_link(self.runtime) and assert(fs.readlink(self.runtime)) or nil
    assert(target or not fs.exists(self.runtime), "unmanaged runtime directory: " .. self.runtime)
    local old_target, new_target = old and "versions/" .. old, new and "versions/" .. new
    assert(target == old_target or (resuming and target == new_target), "unexpected runtime link: " .. self.runtime)
    if target then self:verify_version(fs.basename(target), fs.join(parent, target)) end
end

function Installation:ensure_links(present)
    for _, link in ipairs(links) do
        local relative, target = table.unpack(link)
        local path = fs.join(self.root, relative)
        if present then
            M.secure_directory(self.root, fs.dirname(relative), true)
            if relative == "usr/share/doc/tamlinux" and fs.is_dir(path) and not fs.is_link(path) then
                assert(fs.rmtree(path))
                files.sync_dir(fs.dirname(path))
            end
            files.atomic_symlink(path, target)
            self:log(2, ("  link %s -> %s"):format(relative, target))
        elseif fs.is_link(path) and fs.readlink(path) == target then
            assert(fs.unlink(path))
            files.sync_dir(fs.dirname(path))
            self:log(2, ("  unlink %s"):format(relative))
        end
    end
end

function Installation:select_runtime(digest)
    if digest then
        local generation = fs.join(self.versions, identity(digest))
        assert(fs.is_dir(generation), "cultivar generation is missing: " .. generation)
        self:log(1, ("Activating cultivar generation %s..."):format(digest:sub(1, 12)))
        files.atomic_symlink(self.runtime, "versions/" .. digest)
        self:log(2, ("  link %s -> versions/%s"):format(payload, digest:sub(1, 12)))
        self:ensure_links(true)
    else
        self:log(1, "Removing cultivar runtime links...")
        self:ensure_links(false)
        if fs.is_link(self.runtime) then
            assert(fs.unlink(self.runtime))
            files.sync_dir(fs.dirname(self.runtime))
            self:log(2, ("  unlink %s"):format(payload))
        end
    end
end

function Installation:locked(fn)
    M.secure_directory(self.root, state_path, true)
    local path = fs.join(self.state, "lock")
    local fd = C.open(path, bit.bor(fs.O_CREAT, fs.O_RDWR, fs.O_NOFOLLOW), ffi.cast("mode_t", files.private))
    assert(fd >= 0, path .. ": " .. fs.strerror())
    local ok, result = pcall(function()
        assert(C.flock(fd, bit.bor(fs.LOCK_EX, fs.LOCK_NB)) == 0, path .. ": " .. fs.strerror())
        return fn()
    end)
    C.close(fd)
    if not ok then error(result, 0) end
    return result
end

local function import_tree(source, target, entries, prefix, verify, system, label)
    local parent = fs.dirname(target)
    local keys = sorted_keys(entries)
    local total = #keys
    local step = 500
    files.tempdir(parent, prefix, function(temporary)
        local tree = fs.join(temporary, "tree")
        mkdir_public(tree)
        for i, relative in ipairs(keys) do
            local dest = fs.join(tree, relative)
            mkdir_public(fs.dirname(dest))
            files.copy(fs.join(source, relative), dest, entries[relative][1], new_file)
            if system.verbosity >= 3 then
                system:log(3, "  copy " .. relative)
            elseif system.verbosity >= 1 and total >= step and (i % step == 0 or i == total) then
                system:log(1, ("  Copied %d/%d %s files..."):format(i, total, label))
            end
        end
        if verify then
            system:log(1, ("  Verifying %d %s files..."):format(total, label))
            local function on_verify(relative, count)
                if system.verbosity >= 3 then
                    system:log(3, "  verify " .. relative)
                elseif system.verbosity >= 1 and total >= step and (count % step == 0 or count == total) then
                    system:log(1, ("  Verified %d/%d %s files..."):format(count, total, label))
                end
            end
            assert(manifest.same_files(runtime_file_inventory(tree, on_verify), entries),
                "cultivar files changed during import")
        end
        system:log(1, ("  Syncing %s files to disk..."):format(label))
        files.sync_filesystem(tree)
        assert(fs.rename(tree, target))
        files.sync_dir(parent)
    end)
end

function Installation:retain(stage, digest)
    local t0 = fs.monotonic()
    local source = fs.join(stage, "payload")
    local receipt = manifest.verified_stage(stage, digest)
    manifest.require_supported(receipt.version)
    preflight.require_rootstock(self.root, receipt)
    M.secure_directory(self.root, fs.relpath(self.manifests, self.root), true)
    M.secure_directory(self.root, fs.relpath(self.integration, self.root), true)
    local cultivar, integration = split_files(receipt.files)
    local mpath, generation, idir = self:manifest_path(digest), fs.join(self.versions, digest),
        fs.join(self.integration, digest)
    if fs.is_file(mpath) and (not next(cultivar) or fs.is_dir(generation))
        and (not next(integration) or fs.is_dir(idir)) then
        self:log(1, "Retaining stage (reusing verified generation)...")
        assert(manifest.encode(self:verify_retained(digest)) == manifest.encode(receipt),
            "retained stage differs from the manifest")
        self:log(2, ("Retained generation verified (%.2fs)."):format(fs.monotonic() - t0))
        return
    end
    self:log(1, ("Importing cultivar (%d cultivar, %d integration files)...")
        :format(#sorted_keys(cultivar), #sorted_keys(integration)))
    if next(cultivar) and not fs.is_dir(generation) then
        M.secure_directory(self.root, fs.relpath(self.versions, self.root), true)
        import_tree(fs.join(source, payload), generation, cultivar, ".incoming-", true, self, "cultivar")
    end
    if next(integration) and not fs.is_dir(idir) then
        import_tree(source, idir, integration, ".int-", false, self, "integration")
    end
    files.copy(fs.join(stage, "manifest.json"), mpath, files.data)
    assert(sha256.file(mpath) == digest, "stage manifest changed during import")
    self:log(2, ("Import complete (%.2fs)."):format(fs.monotonic() - t0))
end

function Installation:check(before, after, resuming)
    for _, relative in ipairs(sorted_keys(before, after)) do
        assert(manifest.allowed(relative), "invalid destination: " .. relative)
        M.secure_directory(self.root, fs.dirname(relative))
        local target = fs.join(self.root, relative)
        local found = manifest.fingerprint(target)
        assert(same_entry(found, before[relative]) or (resuming and same_entry(found, after[relative])),
            "unmanaged or modified destination: " .. target)
    end
end

function Installation:check_ownership(all)
    local stock = preflight.detect_rootstock(self.root)
    if not fs.lexists(fs.join(self.root, "var/lib/pacman"))
        and stock ~= "alpine-openrc" and stock ~= "void-runit" and stock ~= "gentoo-openrc" then return end
    local _, integration = split_files(all)
    local placed = sorted_keys(integration)
    for _, link in ipairs(links) do placed[#placed + 1] = link[1] end
    local problems = preflight.ownership_problems(self.root, placed)
    assert(#problems == 0, table.concat(problems, "\n"))
end

local function union(a, b)
    local result = {}
    for k, v in pairs(a) do result[k] = v end
    for k, v in pairs(b) do result[k] = v end
    return result
end

function Installation:check_switch(old, after)
    local before = self:manifest(old).files
    self:check_ownership(union(before, after))
    self:check_runtime(self:runtime_id(old))
    local _, before_placed = split_files(before)
    local _, after_placed = split_files(after)
    self:check(before_placed, after_placed)
end

function Installation:current()
    local record = files.read_json(self.active) or {}
    return { current = optional_id(record.current), previous = optional_id(record.previous),
        anchor = optional_id(record.anchor) }
end

-- Existing two-generation installations acquire the pin on their next switch.
function Installation:anchor(current)
    local digest = current.anchor
    if not digest then
        for _, candidate in ipairs({ current.current, current.previous }) do
            if assert(self:manifest(candidate).version, "missing retained version") == manifest.floor then
                digest = candidate
                break
            end
        end
    end
    if digest then
        assert(self:verify_retained(digest).version == manifest.floor, "wrong recovery anchor version")
    end
    return digest
end

local function state_record(current)
    return { current = current.current or json.null, previous = current.previous or json.null,
        anchor = current.anchor or json.null }
end

function Installation:preview(stage, digest, root_info)
    M.secure_directory(self.root, state_path)
    assert(not fs.lexists(self.pending), "resume or roll back the pending installation")
    assert(stage, "preview requires a source stage")
    local receipt = manifest.verified_stage(stage, digest)
    manifest.require_supported(receipt.version)
    preflight.require_rootstock(self.root, receipt)
    local problems = preflight.runtime_problems(self.root, preflight.feature_packages(receipt))
    assert(#problems == 0, "runtime preflight found problems:\n  " .. table.concat(problems, "\n  "))
    local current = self:current()
    local old = current.current
    self:anchor(current)
    if old then self:verify_retained(old) end
    self:check_switch(old, receipt.files)
    local observed = self:current()
    assert(not fs.lexists(self.pending) and observed.current == old and observed.previous == current.previous,
        "the target changed during preparation; try again")
    return {
        version = receipt.version, components = receipt.components, manifest = digest, root = self.root,
        rootIdentity = { root_info.dev, root_info.ino },
        rollback = old and { kind = "source", manifest = old } or { kind = "clean" },
    }
end

function Installation:switch_files(old, new)
    local t0 = fs.monotonic()
    local before_all, after_all = self:manifest(old).files, self:manifest(new).files
    if new then self:verify_retained(new) end
    self:check_ownership(union(before_all, after_all))
    self:check_runtime(self:runtime_id(old), self:runtime_id(new), true)
    local _, before = split_files(before_all)
    local _, after = split_files(after_all)
    self:check(before, after, true)
    self:log(1, "Updating integration files...")
    local updated = 0
    for _, relative in ipairs(sorted_keys(before, after)) do
        local target, entry = fs.join(self.root, relative), after[relative]
        if not same_entry(manifest.fingerprint(target), entry) then
            if entry then
                M.secure_directory(self.root, fs.dirname(relative), true, false)
                files.copy(fs.join(self.integration, identity(new), relative), target, entry[1], deferred)
                self:log(2, "  + " .. relative)
            else
                assert(fs.unlink(target))
                self:log(2, "  - " .. relative)
            end
            updated = updated + 1
        end
    end
    if updated > 0 then
        self:log(1, ("Updated %d integration files."):format(updated))
        local usr = fs.join(self.root, "usr")
        files.sync_filesystem(fs.is_dir(usr) and usr or self.root)
    else
        self:log(2, "Integration files up to date.")
    end
    self:select_runtime(self:runtime_id(new))
    sync_shells(self.root, new ~= nil)
    local stock = preflight.detect_rootstock(self.root)
    if stock == "alpine-openrc" or stock == "void-runit" or stock == "gentoo-openrc" then
        for _, kind in ipairs(console_texts) do sync_console_text(self.root, self.state, new ~= nil, kind, stock) end
        sync_welcome_mask(self.root, self.state, new ~= nil, stock)
    end
    self:log(2, ("Switch complete (%.2fs)."):format(fs.monotonic() - t0))
end

function Installation:prune(current, opts)
    local running = (not (opts and opts.ignore_running) and self.proc_dir)
        and M.running_versions({ proc_dir = self.proc_dir }) or {}
    local function retained(name)
        return name == current.current or name == current.previous or name == current.anchor or running[name] == true
    end
    local pruned = {}
    for _, directory in ipairs({ self.versions, self.integration }) do
        if fs.is_dir(directory) then
            for _, name in ipairs(assert(fs.listdir(directory))) do
                local path = fs.join(directory, name)
                if name:sub(1, 1) ~= "." and not retained(name) and fs.is_dir(path) then
                    assert(not fs.is_link(path), "unsafe retained directory: " .. path)
                    assert(fs.rmtree(path))
                    pruned[name] = true
                end
            end
        end
    end
    if fs.is_dir(self.manifests) then
        for _, name in ipairs(assert(fs.listdir(self.manifests))) do
            local digest = name:match("^(.*)%.json$")
            if digest and not retained(digest) then
                assert(fs.unlink(fs.join(self.manifests, name)))
                pruned[digest] = true
            end
        end
    end
    local count = 0
    for _, digest in ipairs(sorted_keys(pruned)) do
        count = count + 1
        self:log(2, "  pruned " .. digest:sub(1, 12))
    end
    if count > 0 then
        self:log(1, ("Pruned %d superseded generation(s)."):format(count))
    end
end

function Installation:complete(reverse)
    local pending = assert(files.read_json(self.pending), "no pending source installation")
    local old, new = optional_id(pending.from), optional_id(pending.to)
    if reverse then old, new = new, old end
    local anchor = self:anchor(self:current())
    local new_version
    if new then
        new_version = self:manifest(new).version
        manifest.require_supported(new_version)
        if new_version == manifest.floor then anchor = anchor or new end
    end
    self:switch_files(old, new)
    local current = { current = new, previous = old, anchor = anchor }
    files.write_json(self.active, state_record(current))
    assert(fs.unlink(self.pending))
    files.sync_dir(self.state)
    self:prune(current)
    if new then
        self:log(1, ("Installed Tamlinux %s (%s)."):format(new_version or "unknown", new:sub(1, 12)))
    end
end

function Installation:start(old, new)
    if new then manifest.require_supported(self:manifest(new).version) end
    self:anchor(self:current())
    self:check_switch(old, self:manifest(new).files)
    if old == new then return end
    files.write_json(self.pending, { from = old or json.null, to = new or json.null })
    self:complete()
end

function Installation:uninstall()
    local current = self:current()
    if current.current then self:start(current.current) end
    self:prune({}, { ignore_running = true })
    if fs.lexists(self.active) then assert(fs.unlink(self.active)) end
    files.sync_dir(self.state)
end

local function command(argv)
    return proc.run(argv, { env = { PATH = "/usr/bin:/bin", LC_ALL = "C" }, capture = true, check = true }).stdout
end

-- A container without an init system has no login sessions to protect.
-- systemd marks itself with /run/systemd/system. elogind has no such mark,
-- but like logind it keeps one file per session in /run/systemd/sessions.
-- Package hooks create that directory empty, so only its contents count.
local function login_sessions_possible(run_dir)
    if fs.lexists(fs.join(run_dir, "systemd/system")) then return true end
    local directory = fs.join(run_dir, "systemd/sessions")
    if not fs.lexists(directory) then return false end
    local entries = fs.listdir(directory)
    return not entries or #entries > 0
end

local desktop_exes = { ["tam-pane"] = true, ["tam-dock"] = true }
local versions_prefix = "/usr/lib/tamlinux/versions/"

local function scan_proc(proc_dir)
    local versions, desktop = {}, false
    if not proc_dir or not fs.is_dir(proc_dir) then return versions, desktop end
    local entries = fs.listdir(proc_dir)
    if not entries then return versions, desktop end
    for _, entry in ipairs(entries) do
        if entry:match("^%d+$") then
            local target = fs.readlink(fs.join(proc_dir, entry, "exe"))
            if target then
                target = target:gsub(" %(deleted%)$", "")
                if starts_with(target, versions_prefix) then
                    local digest = target:sub(#versions_prefix + 1):match("^([^/]+)")
                    if digest then versions[digest] = true end
                end
                if desktop_exes[fs.basename(target)] then
                    desktop = true
                end
            end
        end
    end
    return versions, desktop
end

function M.running_versions(opts)
    local proc_dir = (opts and opts.proc_dir) or "/proc"
    local versions = scan_proc(proc_dir)
    return versions
end

function M.desktop_running(opts)
    opts = opts or {}
    local proc_dir = opts.proc_dir
    if proc_dir == nil and opts.run_dir == nil then proc_dir = "/proc" end
    local _, desktop = scan_proc(proc_dir)
    if desktop then return true end
    local cmd = opts.command or command
    if not login_sessions_possible(opts.run_dir or "/run") then return false end
    for entry in cmd({ "/usr/bin/loginctl", "--no-pager", "list-sessions", "--no-legend" }):gmatch("[^\n]+") do
        local session = entry:match("^%s*(%S+)")
        if session then
            local kind = cmd({ "/usr/bin/loginctl", "--no-pager", "show-session", "-p", "Type", "--value",
                "--", session }):match("^%s*(.-)%s*$")
            if kind ~= "tty" and kind ~= "unspecified" and kind ~= "" then
                return true
            end
        end
    end
    return false
end

function M.check_console(opts)
    assert(not M.desktop_running(opts), "end the graphical session before continuing")
end

function M.host()
    return (command({ "/bin/uname", "-n" }):match("^%s*(.-)%s*$"))
end

local function root_info(root, active_uid)
    local stat = fs.stat(root)
    assert(stat and stat.is_dir and stat.uid == active_uid and bit.band(stat.perm, public_write) == 0,
        "test root must be owned by you and privately writable")
    return stat
end

local function approve_entries(directory, uid)
    for _, name in ipairs(assert(fs.listdir(directory))) do
        local path = fs.join(directory, name)
        local info = fs.lstat(path)
        assert(info and (info.is_file or info.is_dir) and info.uid == uid
            and bit.band(info.perm, public_write) == 0, "unsafe staged entry: " .. path)
        if info.is_dir then approve_entries(path, uid) end
    end
end

function M.install_plan(path, opts)
    local t0 = fs.monotonic()
    C.umask(tonumber("022", 8))
    local uid = tonumber(C.geteuid())
    assert(starts_with(path, "/") and not path:find("%z")
        and not (path .. "/"):find("/../", 1, true), "use the absolute path to the approved install plan")
    local parent = fs.dirname(path)
    if uid == 0 then M.secure_directory("/", fs.relpath(parent, "/"))
    else M.secure_directory(fs.dirname(parent), fs.basename(parent)) end
    local info = fs.lstat(path)
    assert(info and info.is_file and info.uid == uid and bit.band(info.perm, public_write) == 0,
        "the install plan must be a privately writable regular file")
    local plan = assert(files.read_json(path))
    local target = plan.target
    local root = target.root
    assert(fs.is_dir(root) and fs.realpath(root) == root, "the approved target must be a canonical root directory")
    local stat = assert(fs.stat(root))
    local bound = target.rootIdentity
    assert(plan.host == M.host() and bound[1] == stat.dev and bound[2] == stat.ino
        and stat.uid == uid and bit.band(stat.perm, public_write) == 0,
        "the approved target host or root identity changed")
    assert(root ~= "/" or uid == 0, "the running root requires root approval")
    local rollback = target.rollback
    local kind = type(rollback) == "table" and rollback.kind
    assert(kind == "clean" or kind == "source", "unsupported rollback mode in approved install plan")
    local digest = identity(target.manifest)
    local stage = fs.join(parent, digest)
    M.secure_directory(parent, digest)
    assert(fs.is_dir(stage), "the approved stage is missing")
    approve_entries(stage, uid)
    local receipt = manifest.verified_stage(stage, digest)
    manifest.require_supported(receipt.version)
    preflight.require_rootstock(root, receipt)
    assert(receipt.version == target.version and manifest.encode(receipt.components) == manifest.encode(target.components),
        "the staged version or Git revisions differ from approval")
    local problems = preflight.runtime_problems(root, preflight.feature_packages(receipt))
    assert(#problems == 0, "runtime preflight found problems:\n  " .. table.concat(problems, "\n  "))
    local system = M.new(root, opts)
    system:locked(function()
        local current = system:current()
        local pending = files.read_json(system.pending)
        local old
        if kind == "clean" then
            -- A rolled back first installation leaves only a previous version.
            assert(not current.current or (current.current == digest and not current.previous),
                "the approved target already has a different source install")
        else
            old = identity(rollback.manifest)
            assert(current.current == old or current.current == digest, "the approved target source install changed")
        end
        if pending then
            assert(optional_id(pending.from) == old and optional_id(pending.to) == digest,
                "a different source transaction is pending")
            system:complete()
            if (root == "/" or (opts and opts.proc_dir)) and M.desktop_running(opts) then
                system:log(1, "Restart the desktop to start the new version.")
            end
            system:log(2, ("Apply complete in %.2fs."):format(fs.monotonic() - t0))
            return
        end
        if current.current == digest then
            system:log(1, ("Tamlinux %s (%s) is already active."):format(receipt.version, digest:sub(1, 12)))
            return
        end
        system:check_switch(current.current, receipt.files)
        system:retain(stage, digest)
        system:start(current.current, digest)
        if (root == "/" or (opts and opts.proc_dir)) and M.desktop_running(opts) then
            system:log(1, "Restart the desktop to start the new version.")
        end
        system:log(2, ("Apply complete in %.2fs."):format(fs.monotonic() - t0))
    end)
end

-- This path is used by the ordinary command and by the transaction fixtures.
function M.run(action, options)
    C.umask(tonumber("022", 8))
    local tx_opts = { verbosity = options.verbosity, write = options.write }
    if options.plan then
        assert(action == "install" and not (options.root or options.stage or options.digest),
            "an install plan supplies the destination and stage")
        M.install_plan(options.plan, tx_opts)
        return
    end
    local path = assert(options.root, "an isolated root or an approved install plan is required")
    local root = assert(fs.realpath(path))
    local recovery_actions = { resume = true, rollback = true, uninstall = true }
    local recovery = root == "/" and options.live_recovery and recovery_actions[action]
    assert(fs.is_dir(root) and not fs.is_link(path)
        and (root ~= "/" or action == "preview" or recovery),
        "this development installer requires an isolated test root")
    local uid = tonumber(C.geteuid())
    if recovery then
        assert(uid == 0, "live recovery requires root approval")
        if action == "uninstall" then M.check_console() end
    end
    local info = root_info(root, root == "/" and action == "preview" and 0 or uid)
    local system = M.new(root, tx_opts)
    if action == "preview" then return system:preview(options.stage, options.digest, info) end
    if action == "status" then
        local current = state_record(system:current())
        current.pending = files.read_json(system.pending) or json.null
        return current
    end
    local t0 = fs.monotonic()
    system:locked(function()
        local current = system:current()
        local pending = fs.exists(system.pending)
        if action == "install" then
            assert(not pending, "resume or roll back the pending installation")
            assert(options.stage and options.digest, "install requires a stage and its SHA-256 manifest digest")
            system:retain(options.stage, identity(options.digest))
            system:start(current.current, options.digest)
            system:log(2, ("Apply complete in %.2fs."):format(fs.monotonic() - t0))
        elseif action == "resume" then
            system:complete()
            if recovery and M.desktop_running() then
                system:log(1, "Restart the desktop to use the active version.")
            end
        elseif action == "uninstall" then
            assert(not pending, "resume or roll back the pending installation before uninstalling")
            system:uninstall()
        elseif action == "rollback" then
            if pending then
                local interrupted = assert(files.read_json(system.pending))
                assert(not options.digest or options.digest == optional_id(interrupted.from),
                    "the pending installation has a different rollback target")
                system:complete(true)
            else
                local active = assert(current.current, "no source installation to roll back")
                local target = options.digest and identity(options.digest) or current.previous
                if target and target ~= active then system:verify_retained(target) end
                system:start(active, target)
            end
            if recovery and M.desktop_running() then
                system:log(1, "Restart the desktop to use the active version.")
            end
        else
            error("unknown source transaction action: " .. action, 0)
        end
    end)
end

return M
