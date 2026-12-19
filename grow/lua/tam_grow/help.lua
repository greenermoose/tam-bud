-- Read the plain-text installation help, which is installed beside Grow.
local fs = require("tam.posix")

local M = {}

local function is_heading(line)
    return line:match("^%d+%. %u%u") or (#line > 20 and line:match("^%u%u+ %u") and not line:match("%l"))
end

-- Compare text without regard to case or hyphens, so wifi finds Wi-Fi.
local function plain(text)
    return (text:lower():gsub("%-", ""))
end

function M.topics(text)
    local topics, body = {}, nil
    for line in (text:gsub("\n*$", "\n")):gmatch("(.-)\n") do
        if is_heading(line) then
            body = {}
            topics[#topics + 1] = { title = line, body = body }
        end
        if body then body[#body + 1] = line end
    end
    for _, topic in ipairs(topics) do
        topic.text = table.concat(topic.body, "\n"):gsub("\n*$", "\n")
    end
    return topics
end

local function list(topics, heading)
    local lines = { heading, "" }
    for _, topic in ipairs(topics) do lines[#lines + 1] = "  " .. topic.title end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Read one by its number or a word from its title: tam grow help alpine"
    lines[#lines + 1] = "Read everything: tam grow help all"
    return table.concat(lines, "\n") .. "\n"
end

-- Return the text for a topic, or nil when nothing matches.
function M.render(text, wanted)
    local topics = M.topics(text)
    if not wanted or wanted == "" then
        return list(topics, "Installation help. It needs no network.")
    end
    if wanted == "all" then return text end
    local word, titles, bodies = plain(wanted), {}, {}
    for _, topic in ipairs(topics) do
        if topic.title:match("^(%d+)%.") == wanted then return topic.text end
        if plain(topic.title):find(word, 1, true) then titles[#titles + 1] = topic end
        if plain(topic.text):find(word, 1, true) then bodies[#bodies + 1] = topic end
    end
    local found = #titles > 0 and titles or bodies
    if #found == 0 then return nil end
    if #found == 1 then return found[1].text end
    return list(found, "Topics that mention " .. wanted .. ":")
end

-- The installed copy sits beside main.lua; a source checkout has docs/.
function M.path(grow_dir)
    for _, path in ipairs({ grow_dir .. "/install-help.txt", grow_dir .. "/../docs/install-help.txt" }) do
        if fs.is_file(path) then return path end
    end
    error("install-help.txt is missing", 0)
end

function M.show(grow_dir, wanted)
    local output = M.render(assert(fs.read_file(M.path(grow_dir))), wanted)
    if not output then
        error("no installation help about '" .. wanted .. "'. Run tam grow help to list the topics.", 0)
    end
    -- A text console cannot scroll back, so page there when less exists.
    if fs.isatty(1) then
        local pager = io.popen("if command -v less >/dev/null 2>&1; then exec less -F; else exec cat; fi", "w")
        if pager then
            pager:write(output)
            pager:close()
            return
        end
    end
    io.write(output)
end

return M
