#!/usr/bin/env luajit
-- pager_screen.lua: Small PTY screen model for the pager's emitted terminal subset.

local here = (debug.getinfo(1, "S").source:match("^@?(.*)/[^/]+$") or ".")
local root = here .. "/.."
package.path = root .. "/tools/lib/?.lua;" .. root .. "/../libtam/lua/?.lua;" .. (os.getenv("HOME") and (os.getenv("HOME") .. "/.local/share/tamlinux/lua/?.lua;") or "") .. "/usr/share/tamlinux/lua/?.lua;" .. here .. "/?.lua;" .. package.path

local bit = require("bit")
local posix = require("tam.posix")
local proc = require("tam.proc")
local re = require("tam.re")

local M = {}

local function copy_set(s)
    local out = {}
    for k in pairs(s) do out[k] = true end
    return out
end

local function set_eq(a, b)
    for k in pairs(a) do if not b[k] then return false end end
    for k in pairs(b) do if not a[k] then return false end end
    return true
end

local function set_subset(sub, sup)
    for k in pairs(sub) do if not sup[k] then return false end end
    return true
end

-- Decode UTF-8 string into array of { char_str, codepoint }
local function utf8_chars(s)
    local out = {}
    local i, len = 1, #s
    while i <= len do
        local b = s:byte(i)
        if b < 0x80 then
            out[#out + 1] = { s:sub(i, i), b }
            i = i + 1
        elseif b < 0xe0 then
            local cp = bit.bor(bit.lshift(bit.band(b, 0x1f), 6), bit.band(s:byte(i + 1) or 0, 0x3f))
            out[#out + 1] = { s:sub(i, i + 1), cp }
            i = i + 2
        elseif b < 0xf0 then
            local cp = bit.bor(bit.lshift(bit.band(b, 0x0f), 12),
                bit.lshift(bit.band(s:byte(i + 1) or 0, 0x3f), 6),
                bit.band(s:byte(i + 2) or 0, 0x3f))
            out[#out + 1] = { s:sub(i, i + 2), cp }
            i = i + 3
        else
            local cp = bit.bor(bit.lshift(bit.band(b, 0x07), 18),
                bit.lshift(bit.band(s:byte(i + 1) or 0, 0x3f), 12),
                bit.lshift(bit.band(s:byte(i + 2) or 0, 0x3f), 6),
                bit.band(s:byte(i + 3) or 0, 0x3f))
            out[#out + 1] = { s:sub(i, i + 3), cp }
            i = i + 4
        end
    end
    return out
end

local Screen = {}
Screen.__index = Screen

local function make_blank_row(cols)
    local row = {}
    for c = 0, cols - 1 do row[c] = { " ", {} } end
    return row
end

function M.Screen(rows, cols, bce)
    local cells = {}
    for r = 0, rows - 1 do cells[r] = make_blank_row(cols) end
    return setmetatable({
        rows = rows,
        cols = cols,
        bce = (bce == nil) and true or bce,
        cells = cells,
        row = 0,
        col = 0,
        attrs = {},
    }, Screen)
end

function Screen:resize(rows, cols)
    local old = self.cells
    local old_rows, old_cols = self.rows, self.cols
    self.rows, self.cols = rows, cols
    self.cells = {}
    for r = 0, rows - 1 do self.cells[r] = make_blank_row(cols) end
    for r = 0, math.min(rows, old_rows) - 1 do
        for c = 0, math.min(cols, old_cols) - 1 do
            self.cells[r][c] = old[r][c]
        end
    end
    self.row = math.min(self.row, rows - 1)
    self.col = math.min(self.col, cols - 1)
end

function Screen:_csi(params, final)
    local raw = params:gsub("^%?", "")
    local nums = {}
    for part in (raw .. ";"):gmatch("([^;]*);") do
        if part ~= "" then
            nums[#nums + 1] = tonumber(part) or 0
        end
    end
    if final == "H" or final == "f" then
        self.row = math.max(0, math.min(self.rows - 1, (nums[1] or 1) - 1))
        self.col = math.max(0, math.min(self.cols - 1, (nums[2] or 1) - 1))
    elseif final == "J" and (#nums == 0 or nums[1] == 2 or nums[1] == 3) then
        for r = 0, self.rows - 1 do self.cells[r] = make_blank_row(self.cols) end
    elseif final == "K" then
        local bg = nil
        if self.bce then
            for k in pairs(self.attrs) do
                if k:sub(1, 2) == "bg" then bg = k; break end
            end
        end
        for c = self.col, self.cols - 1 do
            self.cells[self.row][c] = { " ", bg and { [bg] = true } or {} }
        end
    elseif final == "m" then
        if #nums == 0 or (#nums == 1 and nums[1] == 0) then
            self.attrs = {}
        else
            local k = 1
            while k <= #nums do
                local n = nums[k]
                if n == 0 then
                    self.attrs = {}
                elseif n == 1 then
                    self.attrs.bold = true
                elseif n == 2 then
                    self.attrs.dim = true
                elseif n == 4 then
                    self.attrs.underline = true
                elseif n == 7 then
                    self.attrs.reverse = true
                elseif n == 22 then
                    self.attrs.dim = nil
                elseif n == 27 then
                    self.attrs.reverse = nil
                elseif n == 39 then
                    for a in pairs(copy_set(self.attrs)) do if a:sub(1, 2) == "fg" then self.attrs[a] = nil end end
                elseif n == 49 then
                    for a in pairs(copy_set(self.attrs)) do if a:sub(1, 2) == "bg" then self.attrs[a] = nil end end
                elseif n == 38 and k + 2 <= #nums and nums[k + 1] == 5 then
                    for a in pairs(copy_set(self.attrs)) do if a:sub(1, 2) == "fg" then self.attrs[a] = nil end end
                    self.attrs["fg" .. tostring(nums[k + 2])] = true
                    k = k + 2
                elseif n == 48 and k + 2 <= #nums and nums[k + 1] == 5 then
                    for a in pairs(copy_set(self.attrs)) do if a:sub(1, 2) == "bg" then self.attrs[a] = nil end end
                    self.attrs["bg" .. tostring(nums[k + 2])] = true
                    k = k + 2
                elseif n >= 30 and n <= 37 then
                    self.attrs["fg" .. tostring(n - 30)] = true
                elseif n >= 90 and n <= 97 then
                    self.attrs["fg" .. tostring(n - 90 + 8)] = true
                end
                k = k + 1
            end
        end
    end
end

function Screen:_text(text)
    local chars = utf8_chars(text)
    for i = 1, #chars do
        local ch, cp = chars[i][1], chars[i][2]
        if ch == "\r" then
            self.col = 0
        elseif ch == "\n" then
            if self.row == self.rows - 1 then
                for r = 0, self.rows - 2 do self.cells[r] = self.cells[r + 1] end
                self.cells[self.rows - 1] = make_blank_row(self.cols)
                self.col = 0
            else
                self.row = self.row + 1
                self.col = 0
            end
        elseif ch == "\b" then
            self.col = math.max(0, self.col - 1)
        else
            local w = posix.wcwidth(cp)
            if w < 0 then w = 1 end
            if w > 0 then
                if self.row < self.rows and self.col < self.cols then
                    self.cells[self.row][self.col] = { ch, copy_set(self.attrs) }
                    if w == 2 and self.col + 1 < self.cols then
                        self.cells[self.row][self.col + 1] = { "", copy_set(self.attrs) }
                    end
                end
                self.col = self.col + w
                if self.col >= self.cols then self.col = self.cols - 1 end
            end
        end
    end
end

function Screen:feed(data)
    local i, len = 1, #data
    while i <= len do
        local b = data:byte(i)
        if b == 0x1b then
            if i + 1 > len then break end
            local nxt = data:byte(i + 1)
            if nxt == 0x5b then -- '[' CSI
                local j = i + 2
                while j <= len do
                    local bj = data:byte(j)
                    if bj >= 0x40 and bj <= 0x7e then break end
                    j = j + 1
                end
                if j > len then break end
                self:_csi(data:sub(i + 2, j - 1), data:sub(j, j))
                i = j + 1
            elseif nxt == 0x28 then -- '('
                i = i + 3
            elseif nxt == 0x5d then -- ']' OSC
                local j = i + 2
                while j <= len do
                    local bj = data:byte(j)
                    if bj == 0x07 then break end
                    if bj == 0x1b and j + 1 <= len and data:byte(j + 1) == 0x5c then break end
                    j = j + 1
                end
                if j > len then break end
                i = (data:byte(j) == 0x07) and (j + 1) or (j + 2)
            else
                i = i + 2
            end
        else
            local j = i + 1
            while j <= len and data:byte(j) ~= 0x1b do j = j + 1 end
            self:_text(data:sub(i, j - 1))
            i = j
        end
    end
end

function Screen:line(row)
    local out = {}
    local r = self.cells[row]
    for c = 0, self.cols - 1 do out[c + 1] = r[c][1] end
    return table.concat(out)
end

-- PTY helpers ---------------------------------------------------------------

function M.start(binary, fixture_dir, term, rows, cols, extra_env, page)
    page = page or "pager-plain"
    local env = posix.environ()
    env.TAM_KNOWLEDGE_DIR = fixture_dir
    env.TERM = term
    env.NO_COLOR = nil
    if extra_env then
        for k, v in pairs(extra_env) do env[k] = v end
    end
    return proc.pty_spawn({ binary, "show", page }, { rows = rows, cols = cols, env = env })
end

function M.read_available(pty, timeout, quiet)
    timeout = timeout or 0.08
    if quiet == nil then
        quiet = timeout >= 0.3 and 0.04 or 0.005
    end
    return pty:read_available(timeout, quiet)
end

function M.stop(pty)
    pcall(function() pty:write("q") end)
    return pty:close(1.0)
end

function M.collect_screen(binary, fixture_dir, term, rows, cols, extra_env, page)
    rows, cols = rows or 8, cols or 40
    local pty = M.start(binary, fixture_dir, term, rows, cols, extra_env, page)
    local screen = M.Screen(rows, cols)
    local initial = M.read_available(pty, 0.2)
    screen:feed(initial)
    return pty, screen, initial
end

local function focused_rows(screen)
    local limit = screen.rows >= 5 and (screen.rows - 3) or (screen.rows - 2)
    local out = {}
    for r = 0, limit - 1 do
        for c = 0, screen.cols - 1 do
            if screen.cells[r][c][2].bg236 then
                out[#out + 1] = r
                break
            end
        end
    end
    return out
end

local function eq_list(a, b)
    if #a ~= #b then return false end
    for i = 1, #a do if a[i] ~= b[i] then return false end end
    return true
end

local function check_vanished_history(binary)
    local gone = assert(posix.mkdtemp("tam-gone-"))
    local ok, err = pcall(function()
        local tmpl = '<!DOCTYPE html><html><head><title>%s</title></head><body><h1>%s</h1><p>%s</p></body></html>'
        posix.write_file(gone .. "/index.html", string.format(tmpl, "Index", "Index", "text"))
        posix.write_file(gone .. "/b.html", string.format(tmpl, "Plain page B", "Plain page B", "text"))
        posix.write_file(gone .. "/a.html", string.format(tmpl, "A", "A", 'Go to <a href="b.html">Page B</a>.'))
        local pty, screen = M.collect_screen(binary, gone, "xterm-256color", 24, 80, nil, "page:a.html")
        pty:write("\t"); screen:feed(M.read_available(pty, 0.3))
        pty:write("\r"); screen:feed(M.read_available(pty, 0.4))
        assert(screen:line(0):find("Plain page B", 1, true), screen:line(0))
        posix.unlink(gone .. "/a.html")
        for _ = 1, 2 do
            pty:write("\x1b[D"); screen:feed(M.read_available(pty, 0.4))
            local found = false
            for r = 0, screen.rows - 1 do
                if screen:line(r):find("cannot open", 1, true) then found = true; break end
            end
            assert(found, "expected cannot open after vanished history")
        end
        local rc = M.stop(pty)
        assert(rc == 0, "expected exit 0, got " .. tostring(rc))
    end)
    posix.rmtree(gone)
    if not ok then error(err, 0) end
end

local function check_vanished_forward(binary)
    local gone = assert(posix.mkdtemp("tam-gone-"))
    local ok, err = pcall(function()
        local tmpl = '<!DOCTYPE html><html><head><title>%s</title></head><body><h1>%s</h1><p>%s</p></body></html>'
        posix.write_file(gone .. "/index.html", string.format(tmpl, "Index", "Index", "text"))
        posix.write_file(gone .. "/b.html", string.format(tmpl, "Plain page B", "Plain page B", "text"))
        posix.write_file(gone .. "/a.html", string.format(tmpl, "A", "A", 'Go to <a href="b.html">Page B</a>.'))
        local pty, screen = M.collect_screen(binary, gone, "xterm-256color", 24, 80, nil, "page:a.html")
        pty:write("\t"); screen:feed(M.read_available(pty, 0.3))
        pty:write("\r"); screen:feed(M.read_available(pty, 0.4))
        assert(screen:line(0):find("Plain page B", 1, true), screen:line(0))
        pty:write("\x1b[D"); screen:feed(M.read_available(pty, 0.4))
        assert(screen:line(0):find("A", 1, true), screen:line(0))
        posix.unlink(gone .. "/b.html")
        for _ = 1, 2 do
            pty:write("\x1b[C"); screen:feed(M.read_available(pty, 0.4))
            local found = false
            for r = 0, screen.rows - 1 do
                if screen:line(r):find("cannot open", 1, true) then found = true; break end
            end
            assert(found, "expected cannot open after vanished forward")
        end
        local rc = M.stop(pty)
        assert(rc == 0, "expected exit 0, got " .. tostring(rc))
    end)
    posix.rmtree(gone)
    if not ok then error(err, 0) end
end

local function check_b4_same_href_resize(binary, fixtures)
    local pty, screen = M.collect_screen(binary, fixtures .. "/guide",
        "xterm-256color", 24, 100, nil, "page:b4-same-href.html")
    local function key(bytes)
        pty:write(bytes); screen:feed(M.read_available(pty, 0.3))
    end
    local function focused_text()
        local rows = focused_rows(screen)
        assert(#rows == 1, "expected 1 focused row")
        local out = {}
        for c = 0, screen.cols - 1 do
            local cell = screen.cells[rows[1]][c]
            if cell[2].reverse then out[#out + 1] = cell[1] end
        end
        return table.concat(out)
    end
    local function expect_focus(label)
        local text = focused_text()
        assert(text:gsub("%s+$", "") == label, "expected focus " .. label .. ", got " .. text)
    end
    local function follow_and_back(label)
        expect_focus(label)
        key("\r")
        assert(screen:line(0):find("Fixture Welcome", 1, true), screen:line(0))
        key("\x1b[D")
        expect_focus(label)
    end
    key("\t")
    follow_and_back("First label")
    key("\t")
    follow_and_back("Second label")
    pty:resize(24, 56)
    screen:resize(24, 56)
    screen:feed(M.read_available(pty, 0.3))
    follow_and_back("Second label")
    key("\x1b[Z")
    follow_and_back("First label")
    key("\t")
    expect_focus("Second label")
    assert(M.stop(pty) == 0)
end

local function check_retained_anchors(binary, fixtures)
    local pty, screen = M.collect_screen(binary, fixtures, "xterm-256color",
        9, 40, nil, "pager-anchors")
    local function key(bytes)
        pty:write(bytes); screen:feed(M.read_available(pty, 0.3))
    end
    local function resize(cols)
        pty:resize(9, cols); screen:resize(9, cols)
        screen:feed(M.read_available(pty, 0.3))
    end
    local function expect_heading(heading)
        assert(screen:line(1):find(heading, 1, true), screen:line(1))
    end
    key("\t")
    key("\r")
    expect_heading("Second part")
    resize(20)
    expect_heading("Second part")
    key("\x1b[D")
    key("\t")
    key("\r")
    expect_heading("Third part")
    resize(56)
    expect_heading("Third part")
    key("\x1b[D")
    key("\x1b[Z")
    key("\r")
    expect_heading("Second part")
    key("\x1b[D")
    resize(20)
    key("\r")
    expect_heading("Second part")
    assert(M.stop(pty) == 0)
end

local function check_prose_wrap(binary, fixtures)
    local pty, screen = M.collect_screen(binary, fixtures, "xterm-256color",
        20, 40, nil, "pager-wrap")
    local function row_of(text)
        for row = 1, screen.rows - 4 do
            if screen:line(row):find(text, 1, true) then return row end
        end
        error("missing " .. text)
    end
    row_of("12345678901234 remarkable")
    pty:resize(20, 20)
    screen:resize(20, 20)
    screen:feed(M.read_available(pty, 0.3))
    assert(row_of("remarkable") == row_of("12345678901234") + 1)
    assert(row_of("  four five six") == row_of("- one two three") + 1)
    assert(row_of("  rstuvwxyz") == row_of("  abcdefghijklmnopq") + 1)
    assert(M.stop(pty) == 0)
end

local function main()
    local binary = posix.abspath(arg[1])
    local fixtures = posix.abspath(arg[2])

    local pty, screen, initial = M.collect_screen(binary, fixtures, "xterm-256color")
    assert(screen:line(0):find("Guide > Pager fixture", 1, true), screen:line(0))
    assert(screen:line(1):find("Showing all text", 1, true), screen:line(1))
    assert(screen:line(2):find("First heading", 1, true), screen:line(2))
    local fa = screen.cells[2][0][2]
    assert(fa.bg236 and fa.fg15, "missing focus attrs")
    assert(not initial:find("\x1b[2J", 1, true))

    pty:write("\x1b[A"); screen:feed(M.read_available(pty))
    assert(eq_list(focused_rows(screen), { 1 }))
    pty:write("\x1b[A"); screen:feed(M.read_available(pty))
    assert(eq_list(focused_rows(screen), { 0 }))
    assert(screen.cells[0][screen.cols - 2][2].bg236 and screen.cells[0][screen.cols - 2][2].fg15)
    pty:write("\x1b[B"); screen:feed(M.read_available(pty))
    assert(eq_list(focused_rows(screen), { 1 }))
    pty:write("\x1b[B"); screen:feed(M.read_available(pty))
    assert(eq_list(focused_rows(screen), { 2 }))

    pty:write("g"); screen:feed(M.read_available(pty))
    local has_help = false
    for r = 0, screen.rows - 1 do
        local l = screen:line(r)
        if l:find("Esc to close", 1, true) or l:lower():find("help", 1, true) then has_help = true; break end
    end
    assert(has_help, "help overlay missing")
    pty:write("k"); screen:feed(M.read_available(pty))
    pty:write("?"); screen:feed(M.read_available(pty))
    assert(screen:line(2):find("First heading", 1, true), screen:line(2))
    assert(screen.cells[2][0][2].bg236)

    pty:write("z")
    local ignored = M.read_available(pty)
    assert(ignored == "", "ignored key emitted output")
    pty:write("k"); screen:feed(M.read_available(pty))
    pty:write("k")
    local moved = M.read_available(pty)
    assert(not moved:find("\x1b[2J", 1, true))
    local cups = re.findall([[\x1b\[(\d+);(\d+)H]], moved)
    assert(#cups == 3, "expected 3 CUPs, got " .. #cups)
    screen:feed(moved)
    assert(screen:line(4):find("first attention row", 1, true), screen:line(4))
    M.stop(pty)

    -- Reflow keeps focused text row
    pty, screen = M.collect_screen(binary, fixtures .. "/guide", "xterm-256color", 24, 100, nil, "page:welcome.html")
    for _ = 1, 40 do
        local rows = focused_rows(screen)
        if #rows == 1 and screen:line(rows[1]):find("Welcome line 2", 1, true) then break end
        pty:write("k"); screen:feed(M.read_available(pty))
    end
    assert(#focused_rows(screen) == 1 and screen:line(focused_rows(screen)[1]):find("Welcome line 2", 1, true))
    pty:resize(24, 80); screen:resize(24, 80); screen:feed(M.read_available(pty, 0.2))
    assert(#focused_rows(screen) == 1 and screen:line(focused_rows(screen)[1]):find("Welcome line 2", 1, true))
    pty:resize(24, 100); screen:resize(24, 100); screen:feed(M.read_available(pty, 0.2))
    assert(#focused_rows(screen) == 1 and screen:line(focused_rows(screen)[1]):find("Welcome line 2", 1, true))
    M.stop(pty)

    -- Blank separator remains on blank after reflow
    pty, screen = M.collect_screen(binary, fixtures, "xterm-256color")
    for _ = 1, 20 do
        local rows = focused_rows(screen)
        if #rows == 1 and screen:line(rows[1]):match("^%s*$") then break end
        pty:write("k"); screen:feed(M.read_available(pty))
    end
    assert(#focused_rows(screen) == 1 and screen:line(focused_rows(screen)[1]):match("^%s*$"))
    pty:resize(8, 30); screen:resize(8, 30); screen:feed(M.read_available(pty, 0.2))
    assert(#focused_rows(screen) == 1 and screen:line(focused_rows(screen)[1]):match("^%s*$"))
    M.stop(pty)

    -- Width resize relayouts retained parsed blocks
    pty, screen = M.collect_screen(binary, fixtures, "xterm-256color", 8, 40)
    pty:resize(4, 12)
    local resized = M.read_available(pty, 0.2)
    assert(not resized:find("\x1b[2J", 1, true))
    screen:resize(4, 12); screen:feed(resized)
    local seen = {}
    for _ = 1, 32 do
        for r = 1, screen.rows - 3 do seen[#seen + 1] = screen:line(r) end
        pty:write("k"); screen:feed(M.read_available(pty))
    end
    local norm = table.concat(seen):gsub("%s+", "")
    for _, w in ipairs({ "first", "attention", "row", "unbroken-to", "ken-abcdefghijklmno" }) do
        assert(norm:find(w, 1, true), "missing " .. w)
    end
    M.stop(pty)

    for _, geom in ipairs({ { 2, 8 }, { 3, 15 }, { 3, 16 }, { 3, 40 } }) do
        pty, screen = M.collect_screen(binary, fixtures, "xterm-256color", geom[1], geom[2])
        pty:write("k")
        local mv = M.read_available(pty)
        screen:feed(mv)
        assert(not mv:find("\x1b[2J", 1, true))
        M.stop(pty)
    end

    -- Split DECRQM reply
    pty, screen, initial = M.collect_screen(binary, fixtures, "xterm-256color")
    assert(initial:find("\x1b[?2026$p", 1, true))
    pty:write("\x1b[?20"); posix.sleep(0.02); pty:write("2k6;2$y")
    local synced = M.read_available(pty, 0.3)
    assert(synced:find("\x1b[?2026h", 1, true) and synced:find("\x1b[?2026l", 1, true))
    M.stop(pty)

    -- Rejected DECRQM status 0
    pty = M.collect_screen(binary, fixtures, "xterm-256color")
    pty:write("\x1b[?2026;0$y"); M.read_available(pty, 0.2)
    pty:write("k")
    local rejected = M.read_available(pty)
    assert(not rejected:find("\x1b[?2026h", 1, true) and not rejected:find("\x1b[?2026l", 1, true))
    M.stop(pty)

    -- ] and [ link navigation
    pty, screen = M.collect_screen(binary, fixtures, "xterm-256color", 8, 40, nil, "nav-grid")
    for _, k in ipairs({ "k", "k", "]" }) do pty:write(k); screen:feed(M.read_available(pty)) end
    local lrow = nil
    for r = 0, screen.rows - 1 do if screen:line(r):find("TopRight", 1, true) then lrow = r; break end end
    local tr_col = screen:line(lrow):find("TopRight", 1, true) - 1
    assert(screen.cells[lrow][tr_col][2].reverse)
    pty:write("["); screen:feed(M.read_available(pty))
    local tl_col = screen:line(lrow):find("TopLeft", 1, true) - 1
    assert(screen.cells[lrow][tl_col][2].reverse)
    M.stop(pty)

    -- Link destination in status row reuses link styling
    pty, screen = M.collect_screen(binary, fixtures .. "/guide", "xterm-256color", 12, 80, nil, "index")
    pty:write("\t"); screen:feed(M.read_available(pty, 0.2))
    local srow = screen.rows - 3
    assert(screen:line(srow):find("-> welcome.html", 1, true), screen:line(srow))
    local wrow, wcol
    for r = 0, srow - 1 do
        local pos = screen:line(r):find("Welcome", 1, true)
        if pos then wrow, wcol = r, pos - 1; break end
    end
    local sattrs = screen.cells[srow][0][2]
    local lattrs = screen.cells[wrow][wcol][2]
    assert(set_eq(sattrs, lattrs))
    assert(set_subset({ bg236 = true, fg15 = true, bold = true, reverse = true }, sattrs))
    M.stop(pty)

    -- Linux console 8-color profile & quit scroll
    pty, screen = M.collect_screen(binary, fixtures, "linux")
    assert(screen.cells[2][0][2].reverse)
    local page_before = {}
    for r = 0, screen.rows - 1 do page_before[r] = screen:line(r) end
    pty:write("q"); screen:feed(M.read_available(pty, 0.4))
    pty:close(1.0)
    for r = 0, screen.rows - 2 do assert(screen:line(r) == page_before[r + 1]) end
    assert(screen:line(screen.rows - 1):match("^%s*$"))
    assert(screen.row == screen.rows - 1 and screen.col == 0)

    -- Linux semantic colors
    pty, screen = M.collect_screen(binary, fixtures, "linux")
    assert(set_subset({ bold = true, fg4 = true }, screen.cells[0][0][2]))
    pty:write("k"); screen:feed(M.read_available(pty, 0.2))
    assert(set_subset({ bold = true, fg6 = true }, screen.cells[2][0][2]))
    assert(not screen.cells[2][0][2].reverse)
    M.stop(pty)

    -- NO_COLOR
    pty, screen = M.collect_screen(binary, fixtures, "linux", 8, 40, { NO_COLOR = "1" })
    assert(screen.cells[2][0][2].reverse)
    pty:write("k"); screen:feed(M.read_available(pty, 0.2))
    assert(not screen.cells[2][0][2].fg6)
    M.stop(pty)

    pty, screen = M.collect_screen(binary, fixtures, "xterm-256color", 8, 40, { NO_COLOR = "1" })
    assert(screen.cells[2][0][2].reverse)
    M.stop(pty)
    pty, screen = M.collect_screen(binary, fixtures, "xterm-256color", 8, 40, { NO_COLOR = "" })
    assert(screen.cells[2][0][2].bg236)
    M.stop(pty)

    -- TERM=dumb
    pty = M.start(binary, fixtures, "dumb", 8, 40)
    local plain = M.read_available(pty, 0.4)
    assert(pty:close(1.0) == 0)
    assert(not plain:find("\x1b", 1, true) and plain:find("First heading", 1, true))

    -- One-row & two-row empty
    pty, screen = M.collect_screen(binary, fixtures, "xterm-256color", 1, 12)
    assert(not screen:line(0):match("^%s*$"))
    assert(not screen:line(0):find("L1 ", 1, true))
    M.stop(pty)

    pty, screen = M.collect_screen(binary, fixtures, "xterm-256color", 2, 20, nil, "pager-empty")
    assert(not screen:line(0):find("L1 0-0/0", 1, true))
    assert(screen:line(1):find("L1 0-0/0", 1, true))
    assert(not (screen:line(0) .. screen:line(1)):find("L1/0", 1, true))
    M.stop(pty)

    -- In-page anchors
    pty, screen = M.collect_screen(binary, fixtures, "xterm-256color", 9, 40, nil, "pager-anchors")
    pty:write("\t"); screen:feed(M.read_available(pty))
    pty:write("\r"); screen:feed(M.read_available(pty))
    assert(screen:line(1):find("Second part", 1, true), screen:line(1))
    assert((screen:line(2) .. screen:line(3)):find("second body", 1, true))
    pty:write("\x1b[D"); screen:feed(M.read_available(pty))
    local f3 = false
    for r = 1, 6 do if screen:line(r):find("Third part", 1, true) then f3 = true end end
    assert(f3)
    pty:write("\t"); screen:feed(M.read_available(pty))
    pty:write("\x1b[C"); screen:feed(M.read_available(pty))
    assert(screen:line(1):find("Third part", 1, true), screen:line(1))
    pty:resize(6, 20); screen:resize(6, 20); screen:feed(M.read_available(pty, 0.2))
    local f3b = false
    for r = 1, 4 do if screen:line(r):find("Third part", 1, true) then f3b = true end end
    assert(f3b)
    pty:write("\x1b[D"); screen:feed(M.read_available(pty))
    local f2b = false
    for r = 1, 4 do if screen:line(r):find("Second part", 1, true) then f2b = true end end
    assert(f2b)
    M.stop(pty)

    -- Scrolling status row on overflowing page
    local function parse_pos(line)
        local c, f, l, t = line:match("L([0-9b]+)%s+(%d+)%-(%d+)/(%d+)")
        assert(c, "position metric missing in: " .. line)
        return (c == "b") and 0 or tonumber(c), tonumber(f), tonumber(l), tonumber(t)
    end

    pty, screen = M.collect_screen(binary, fixtures, "xterm-256color", 8, 40, nil, "pager-plain")
    local c_rows = 4
    local cur, first, last, total = parse_pos(screen:line(6))
    assert(first == 1 and last == c_rows - 1 and total > c_rows)

    local prev_last = last
    pty:write(" "); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(6))
    assert(first == prev_last and cur == prev_last and last == prev_last + c_rows - 1)

    prev_last = last
    pty:write("\x1b[6~"); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(6))
    assert(first == prev_last and cur == prev_last and last == prev_last + c_rows - 1)

    for _ = 1, 3 do pty:write(" "); screen:feed(M.read_available(pty)) end
    cur, first, last, total = parse_pos(screen:line(6))
    assert(last == total and first == total - c_rows + 1 and cur == first)

    pty:write(" "); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(6))
    assert(cur == total and last == total and first == total - c_rows + 1)

    local prev_first = first
    pty:write("\x1b[5~"); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(6))
    assert(last == prev_first and last - first + 1 == c_rows and cur == first)

    prev_first = first
    pty:write("\x1b[32;2u"); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(6))
    assert(last == prev_first and last - first + 1 == c_rows and cur == first)

    for _ = 1, 3 do pty:write("b"); screen:feed(M.read_available(pty)) end
    cur, first, last, total = parse_pos(screen:line(6))
    assert(first == 1 and last == c_rows - 1)

    pty:write("b"); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(6))
    assert(cur == 1 and first == 1)

    pty:write(" "); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(6))
    assert(first == c_rows - 1)
    pty:write("\x1b[27;2;32~"); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(6))
    assert(first == 1)

    pty:write("c"); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(6))
    assert(last == total and last - first + 1 == c_rows)
    M.stop(pty)

    -- Single-screen document
    pty, screen = M.collect_screen(binary, fixtures, "xterm-256color", 24, 80, nil, "nav-grid")
    cur, first, last, total = parse_pos(screen:line(22))
    assert(total <= 21 and cur == 1)
    pty:write(" "); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(22))
    assert(cur == total)
    pty:write("\x1b[5~"); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(22))
    assert(cur == 1)
    M.stop(pty)

    -- Revision stamp row
    local rows, cols = 8, 70
    local stamp = "Rev 3 Last updated 2026-11-16 10:00"
    pty, screen = M.collect_screen(binary, fixtures .. "/revision", "xterm-256color", rows, cols, nil, "revision")
    c_rows = rows - 4
    cur, first, last, total = parse_pos(screen:line(rows - 2))
    assert(first == 1 and last == c_rows - 1 and total > c_rows)
    local f2 = screen:line(rows - 2)
    local f2_trim = f2:gsub("%s+$", "")
    assert(f2_trim:sub(-#stamp) == stamp, f2)
    local scol = cols - 1 - #stamp
    assert(f2:sub(scol + 1, scol + #stamp) == stamp, f2)
    assert(screen.cells[rows - 2][scol][2].dim and screen.cells[rows - 2][scol][2].bg236)
    for r = 0, rows - 3 do assert(not screen:line(r):find(stamp, 1, true)) end

    pty:write("2"); screen:feed(M.read_available(pty))
    assert(screen:line(rows - 3):find("Level 2 Learner", 1, true))
    assert(screen.cells[rows - 3][0][2].bg236)
    assert(screen:line(rows - 2):gsub("%s+$", ""):sub(-#stamp) == stamp)

    pty:write("c"); screen:feed(M.read_available(pty))
    cur, first, last, total = parse_pos(screen:line(rows - 2))
    assert(cur == total and last == total and first == total - c_rows + 1)
    assert(eq_list(focused_rows(screen), { rows - 4 }))
    assert(screen:line(rows - 2):gsub("%s+$", ""):sub(-#stamp) == stamp)
    M.stop(pty)

    -- Short terminal drops status row
    pty, screen = M.collect_screen(binary, fixtures .. "/revision", "xterm-256color", 4, 70, nil, "revision")
    assert(not screen:line(0):find("Rev 3 Last updated", 1, true))
    assert(not screen:line(1):find("Rev 3 Last updated", 1, true))
    assert(screen:line(2):find(stamp, 1, true))
    M.stop(pty)

    check_vanished_history(binary)
    check_vanished_forward(binary)
    check_b4_same_href_resize(binary, fixtures)
    check_retained_anchors(binary, fixtures)
    check_prose_wrap(binary, fixtures)

    io.stdout:write("ok - pager PTY screen model: same-href Tab/Enter and history at 100 and 56 columns, anchor jumps and word wrapping at 20 columns, focus, row diffs, capability fallback, tiny geometry, link status, and revision stamp\n")
end

if arg and arg[0] and arg[0]:match("pager_screen%.lua$") then
    main()
end

return M
