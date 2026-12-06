-- dev/build.lua: Step 5 — build/test selection, optional prompts, and failure explanation.
-- May require: re, dev.util, dev.context, dev.exec.
-- Also exports is_corpus_only_change for dev.publish.

local posix = require("posix")
local re = require("re")
local util = require("dev.util")
local context = require("dev.context")
local exec = require("dev.exec")

local trim = util.trim
local split_lines = util.split_lines

local M = {}

function M.find_installed_tam()
    local env_reader = os.getenv("TAM_READER")
    local candidates = {
        env_reader and env_reader ~= "" and env_reader or nil,
        posix.join(os.getenv("HOME") or "", ".local", "bin", "tam"),
        util.which("tam"),
        "/usr/bin/tam",
    }
    for i = 1, 4 do
        local path = candidates[i]
        if path and path ~= "" and posix.is_file(path) and posix.C.access(path, 1) == 0 then
            return path
        end
    end
    return nil
end

M.PAGE_CHECKS = {
    "tools/corpus_pipeline.lua check",
    "tools/corpus_pipeline.py check",
    "tools/build-index.lua",
    "tools/build-index.py",
    "tools/lint-corpus.lua",
    "tools/lint-corpus.py",
    "tests/test_lint_corpus.lua",
    "tests/test_lint_corpus.py",
    "tests/test_build_index.lua",
    "tests/test_build_index.py",
    "tests/guide.lua",
    "tests/guide.sh",
}
M.RECIPE_RE = re.compile("^(tests/\\S+|luajit |python3 |TAM_TEST_SKIP_OLLAMA=)")
M.TIMED_RECIPE_RE = re.compile("^==> \\[start\\] [^:]+: (.+)$")
M.PAGE_ONLY_OTHER = { ["ROADMAP.md"] = true }

function M.prompt_coverage_gap_check()
    while true do
        local ans = trim(context.read_answer("Run the component coverage gap check? [y/N]: ")):lower()
        if ans == "" or ans == "n" or ans == "no" then
            return false
        end
        if ans == "y" or ans == "yes" then
            return true
        end
        print("Please answer 'y' (yes) or 'n' (no).")
    end
end

function M.prompt_unit_tests()
    while true do
        local ans = trim(context.read_answer("Run tooling unit tests (test_build_index, etc.)? [y/N]: ")):lower()
        if ans == "" or ans == "n" or ans == "no" then
            return false
        end
        if ans == "y" or ans == "yes" then
            return true
        end
        print("Please answer 'y' (yes) or 'n' (no).")
    end
end

function M.failing_check(output)
    local last = nil
    for _, line in ipairs(split_lines(output)) do
        local timed_recipe = M.TIMED_RECIPE_RE:match(line)
        if timed_recipe then
            line = timed_recipe:group(1)
        end
        if M.RECIPE_RE:match(line) then
            last = trim(line)
        end
    end
    return last
end

function M.is_corpus_only_change(changes)
    if #changes.corpus == 0 or #changes.command > 0 then
        return false
    end
    for i = 1, #changes.other do
        if not M.PAGE_ONLY_OTHER[changes.other[i]] then
            return false
        end
    end
    return true
end

function M.explain_test_failure(output, changes)
    local lines = {}
    for _, line in ipairs(split_lines(output)) do
        if line:sub(1, 4) == "FAIL" then
            lines[#lines + 1] = line
        end
    end
    local check = M.failing_check(output)
    local page_check = false
    if check then
        for i = 1, #M.PAGE_CHECKS do
            if check:find(M.PAGE_CHECKS[i], 1, true) then
                page_check = true
                break
            end
        end
    end
    local page_only = M.is_corpus_only_change(changes)
    if check == nil then
        lines[#lines + 1] = "The build failed before the tests ran."
    else
        lines[#lines + 1] = "Failing check: " .. check
    end
    if page_only and not page_check then
        lines[#lines + 1] = "You changed only pages, and this is not a page check: it is a build, " ..
            "command or repository test. Your pages are probably fine. Ask an agent " ..
            "to fix the named test, then run make dev again; it keeps your version bump."
    elseif page_check then
        lines[#lines + 1] = "This check reads the pages. Fix the page it names, then run make dev again."
    end
    return lines
end

function M.step_build_and_test(root, changes)
    print("== 5. Build and test ==")
    local is_corpus_only = M.is_corpus_only_change(changes)
    local target = is_corpus_only and "corpus-check" or "test"

    local extra_args = {}
    if not M.prompt_coverage_gap_check() then
        print("Skipping the component coverage gap check for this run.")
        extra_args[#extra_args + 1] = "SKIP_COVERAGE_CHECK=1"
    end

    local run_tool_tests = false
    if is_corpus_only then
        if M.prompt_unit_tests() then
            run_tool_tests = true
        else
            print("Skipping tooling unit tests for this corpus-only run.")
            extra_args[#extra_args + 1] = "SKIP_UNIT_TESTS=1"
        end
    end

    local make_args = { target }
    if is_corpus_only then
        local reader = M.find_installed_tam()
        if not reader then
            context.dev_error("corpus-only check needs an installed tam binary (or set TAM_READER); build/install tam first.")
        end
        make_args[#make_args + 1] = "TAM_READER=" .. reader
        local alot_src = posix.join(posix.dirname(tostring(root)), "tam-alot")
        if posix.is_dir(posix.join(alot_src, "knowledge")) then
            make_args[#make_args + 1] = "TAM_ALOT_SRC=" .. alot_src
        end
    end
    for i = 1, #extra_args do make_args[#make_args + 1] = extra_args[i] end
    make_args[#make_args + 1] = { stream = true }
    local res = exec.run_make(root, unpack(make_args))
    if res.code ~= 0 then
        print()
        print(table.concat(M.explain_test_failure(res.stdout, changes), "\n"))
        context.dev_error(string.format("make %s failed; version edits remain in the working tree.", target))
    end
    if is_corpus_only then
        if run_tool_tests then
            local tools_res = exec.run_make(root, "corpus-tool-tests", { stream = true })
            if tools_res.code ~= 0 then
                context.dev_error("corpus tooling tests failed")
            end
        end
        local repo_res = exec.run_make(root, "check-repo", { stream = true })
        if repo_res.code ~= 0 then
            context.dev_error("repository consistency check failed")
        end
    end
    print(string.format("make %s passed.", target))
end

return M
