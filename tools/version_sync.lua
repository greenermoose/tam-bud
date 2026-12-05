#!/usr/bin/env luajit
-- version_sync.lua: Deterministic version synchronization for tam knowledge corpus.
-- Implements CRDT-inspired component-wise max merge with deterministic patch bump.

local script_dir = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
package.path = script_dir .. "/?.lua;" .. script_dir .. "/lib/?.lua;" .. package.path

local posix = require("posix")
local re = require("re")
local json = require("json")

local M = {}

-- Version tuple: {major, minor, patch}
function M.parse(ver_str)
    if not ver_str or ver_str == "" then
        return {0, 0, 0}
    end
    local m, n, p = ver_str:match("^(%d+)%.(%d+)%.(%d+)$")
    if not m then
        return nil
    end
    return { tonumber(m), tonumber(n), tonumber(p) }
end

function M.format(t)
    if not t then return "0.0.0" end
    return string.format("%d.%d.%d", t[1] or 0, t[2] or 0, t[3] or 0)
end

function M.max(a, b)
    if not a then return b end
    if not b then return a end
    return {
        math.max(a[1] or 0, b[1] or 0),
        math.max(a[2] or 0, b[2] or 0),
        math.max(a[3] or 0, b[3] or 0),
    }
end

function M.bump_patch(t)
    local r = { t[1] or 0, t[2] or 0, (t[3] or 0) + 1 }
    return r
end

function M.bump_minor(t)
    local r = { t[1] or 0, (t[2] or 0) + 1, 0 }
    return r
end

function M.bump_major(t)
    local r = { (t[1] or 0) + 1, 0, 0 }
    return r
end

function M.compare(a, b)
    if not a and not b then return 0 end
    if not a then return -1 end
    if not b then return 1 end
    for i = 1, 3 do
        if a[i] ~= b[i] then
            return a[i] > b[i] and 1 or -1
        end
    end
    return 0
end

function M.read_version(root)
    local path = posix.join(root, "knowledge", "version")
    if not posix.is_file(path) then
        return nil
    end
    local text = posix.read_file(path)
    if not text then return nil end
    local ver = text:match("^%s*(.-)%s*$")
    return M.parse(ver)
end

function M.read_version_git(root)
    local proc = require("proc")
    local res = proc.run({ "git", "-C", root, "show", "HEAD:knowledge/version" }, { capture = true, check = false })
    if res.code == 0 then
        local ver = res.stdout:match("^%s*(.-)%s*$")
        return M.parse(ver)
    end
    return nil
end

function M.write_version(root, tuple, summary)
    local path = posix.join(root, "knowledge", "version")
    local ver_str = M.format(tuple)
    assert(posix.write_file(path, ver_str .. "\n"))
    
    -- Update ROADMAP.md
    local roadmap = posix.join(root, "ROADMAP.md")
    if posix.is_file(roadmap) then
        local text = posix.read_file(roadmap) or ""
        
        -- Update "Current version" line
        text = text:gsub(
            "(- %*%*Current version:%*%* `)%d+%.%d+%.%d+(`.*)",
            "%1" .. ver_str .. "%2"
        )
        
        -- Insert history row if not present
        local history_pattern = "## (?:%d+%. )?Delivered history"
        local heading = text:match(history_pattern)
        if heading then
            local row_pattern = "| %*%*" .. ver_str .. " corpus%*%* |"
            if not text:find(row_pattern) then
                local today = os.date("%Y-%m-%d")
                local summary_text = summary or "Version " .. ver_str
                local new_row = string.format("| **%s corpus** | %s | Done (%s) | %s |\n", ver_str, summary_text, today, summary_text)
                
                -- Find the history section table and insert after the last version row
                local section_start = text:find(history_pattern)
                if section_start then
                    local section_end = text:find("\n## ", section_start + 1) or #text + 1
                    local section = text:sub(section_start, section_end)
                    local last_row = section:match("(| %*%*%d+%.%d+%.%d+ .- |)")
                    if last_row then
                        local insert_pos = section_start + section:find(last_row) + #last_row
                        text = text:sub(1, insert_pos) .. "\n" .. new_row .. text:sub(insert_pos + 1)
                    end
                end
            end
        end
        
        assert(posix.write_file(roadmap, text))
    end
    
    return ver_str
end

function M.sync_versions(local_root, remote_root, has_local_changes, has_remote_changes, bump_type)
    bump_type = bump_type or "patch"
    local local_ver = M.read_version(local_root) or {0, 0, 0}
    local remote_ver = nil
    
    if remote_root and posix.is_dir(posix.join(remote_root, "knowledge")) then
        remote_ver = M.read_version(remote_root)
    end
    
    -- If remote not found locally, try git fetch
    if not remote_ver and remote_root then
        remote_ver = M.read_version_git(remote_root)
    end
    
    local merged = M.max(local_ver, remote_ver or {0, 0, 0})
    
    -- Bump according to bump_type if either side has changes
    if has_local_changes or has_remote_changes then
        if bump_type == "major" then
            merged = M.bump_major(merged)
        elseif bump_type == "minor" then
            merged = M.bump_minor(merged)
        else
            merged = M.bump_patch(merged)
        end
    end
    
    -- Write to local
    local summary = nil
    if has_local_changes then
        summary = "Sync with " .. (remote_root and "remote" or "local") .. " changes"
    end
    M.write_version(local_root, merged, summary)
    
    -- Write to remote if accessible
    if remote_root and posix.is_dir(posix.join(remote_root, "knowledge")) then
        M.write_version(remote_root, merged, summary)
    end
    
    return M.format(merged)
end

function M.format_tuple(t)
    return M.format(t)
end

-- ROADMAP.md format detection
function M.detect_roadmap_format(root)
    local roadmap = posix.join(root, "ROADMAP.md")
    if not posix.is_file(roadmap) then return nil end
    local text = posix.read_file(roadmap) or ""
    if text:match("%- %*%*Current version:%*%* `") then
        return "tam-alot"
    elseif text:match("%*%*Current Corpus Version:%*%* `") then
        return "tam-bud"
    end
    return nil
end

function M.validate_roadmap_sync(root)
    local ver = M.read_version(root)
    if not ver then
        return false, "knowledge/version missing or invalid"
    end
    local ver_str = M.format(ver)
    
    local roadmap = posix.join(root, "ROADMAP.md")
    if not posix.is_file(roadmap) then
        return false, "ROADMAP.md missing"
    end
    local text = posix.read_file(roadmap) or ""
    
    -- Check for current version header (supports both formats)
    local has_header = text:match("%- %*%*Current version:%*%* `" .. ver_str .. "`") or
                       text:match("%*%*Current Corpus Version:%*%* `" .. ver_str .. "`")
    if not has_header then
        return false, "ROADMAP.md missing current version header for " .. ver_str
    end
    
    -- Check for history row
    local history_row = "| %*%*" .. ver_str .. " corpus%*%* |"
    if not text:find(history_row) then
        return false, "ROADMAP.md missing history row for " .. ver_str
    end
    
    return true, "OK"
end

return M