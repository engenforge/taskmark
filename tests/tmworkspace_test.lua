#!/usr/bin/env lua
-- tests/tmworkspace_test.lua — tests for tmworkspace.lua: `tm overview` and
-- `tm check-refs` over the repositories of a workspace. The scratch
-- repositories are bare `.git` markers, so the suite never runs git.

local script_dir = (arg[0] or "./tests/tmworkspace_test.lua"):match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/../src/?.lua;" .. package.path

local tmio = require("tmio")
local tmworkspace = require("tmworkspace")

local passed, failed = 0, 0
local function check(group, name, ok, detail)
    if ok then
        passed = passed + 1
        print(string.format("[PASS] %s: %s", group, name))
    else
        failed = failed + 1
        print(string.format("[FAIL] %s: %s%s", group, name, detail and (" -- " .. tostring(detail)) or ""))
    end
end
local function has(s, fragment) return s:find(fragment, 1, true) ~= nil end

local tmp = string.format("/tmp/tm_workspace_test_%d_%s", os.time(), tmio.unique_token())
local root = tmp .. "/ws"
local tm_path = tmio.realpath(script_dir .. "/../src") .. "/tm"

local function write(path, body)
    tmio.mkdir_p(path:match("^(.*)/"))
    local f = assert(io.open(path, "w")); f:write(body); f:close()
end

-- Run tm in `dir` with a private global configuration. Returns stdout and
-- stderr together, and the exit status.
local function tm(dir, args)
    local p = io.popen(string.format("cd %s && XDG_CONFIG_HOME=%s HOME=%s lua %s %s 2>&1; echo __CODE__$?",
        tmio.shell_quote(dir), tmio.shell_quote(tmp .. "/xdg"), tmio.shell_quote(tmp),
        tmio.shell_quote(tm_path), args))
    local out = p:read("*a"); p:close()
    return (out:gsub("__CODE__%d+%s*$", "")), tonumber(out:match("__CODE__(%d+)%s*$"))
end

-- The workspace: itself a repository, `alpha`, `beta` one level down, a
-- repository keeping its files in the legacy directory, one with no tasks,
-- a worktree of alpha, and alpha's task directory mounted as a worktree.
tmio.mkdir_p(root .. "/.git")
write(root .. "/.tasks/active.tm.md", "# Goals\n\n- [ ] Ship alpha id:goal1\n    > **Notes:** done when `alpha:a1b2c` is.\n")
tmio.mkdir_p(root .. "/alpha/.git")
write(root .. "/alpha/.tasks/.git", "gitdir: " .. root .. "/alpha/.git/worktrees/tasks\n")
write(root .. "/alpha/.tasks/active.tm.md",
    "# S\n\n- [ ] +api Open in alpha id:a1b2c\n    > **Claimed:** 2026-12-26 s1\n\n- [x] Done in alpha id:a2b2c\n")
write(root .. "/alpha/.tasks/future.tm.md", "# F\n\n- [ ] Later in alpha id:a3b2c\n")
write(root .. "/alpha/.tasks/completed.tm.md", "# C\n\n- [x] Old in alpha id:a4b2c\n")
write(root .. "/alpha/.tasks/archive/2026/2026-01.tm.md", "# A\n\n- [x] Aged in alpha id:a5b2c\n")
write(root .. "/alpha/build/wt/.git", "gitdir: " .. root .. "/alpha/.git/worktrees/wt\n")
tmio.mkdir_p(root .. "/group/beta/.git")
write(root .. "/group/beta/.tasks/active.tm.md", "# S\n\n- [ ] Open in beta id:b1b2c\n")
tmio.mkdir_p(root .. "/legacy/.git")
write(root .. "/legacy/doc/tasks/active.tm.md", "# S\n\n- [x] Nothing pending id:c1b2c\n")
tmio.mkdir_p(root .. "/plain/.git")

-- ── Discovery ─────────────────────────────────────────────────────────────

do
    local names = {}
    for _, r in ipairs(tmworkspace.repos(root)) do names[#names + 1] = r.name .. "=" .. r.path end
    check("repos", "each repository with task files once, the root included, worktrees left out",
        table.concat(names, " ") == "ws=. alpha=alpha beta=group/beta legacy=legacy", table.concat(names, " "))
end

-- ── Citations in text ─────────────────────────────────────────────────────

do
    local known = { alpha = true, ["my.repo-2"] = true, id = true, git = true }
    local function cites(text)
        local out = {}
        for _, c in ipairs(tmworkspace.citations_in(text, known)) do out[#out + 1] = c.repo .. ":" .. c.id end
        return table.concat(out, " ")
    end
    check("citations", "in prose, code spans, and at the end of a sentence",
        cites("see alpha:a1b2c, `my.repo-2:k7q2x` and alpha:m3x8a.") == "alpha:a1b2c my.repo-2:k7q2x alpha:m3x8a")
    check("citations", "a path before the name is allowed", cites("group/alpha:a1b2c") == "alpha:a1b2c")
    check("citations", "only known repositories, and never id: or git:",
        cites("gamma:a1b2c xalpha:a1b2c id:a1b2c git:a1b2c3d due:2026") == "")
    check("citations", "not a line number, a date, a version, or a longer word",
        cites("alpha:123 alpha:2026-12-26 alpha:1234.5 alpha:a1b2C alpha:a1b2c_x alpha: a1b2c") == "",
        cites("alpha:123 alpha:2026-12-26 alpha:1234.5 alpha:a1b2C alpha:a1b2c_x alpha: a1b2c"))
end

-- ── tm overview ───────────────────────────────────────────────────────────

do
    local out, code = tm(root, "overview --workspace " .. root)
    check("overview", "lists pending tasks grouped by repository",
        code == 0 and has(out, "== ws (.)\n[goal1] Ship alpha id:goal1\n")
            and has(out, "== alpha (alpha)\n[a1b2c] +api Open in alpha id:a1b2c (claimed: 2026-12-26 s1)\n")
            and has(out, "== beta (group/beta)\n[b1b2c] Open in beta id:b1b2c\n"), out)
    check("overview", "a repository with nothing to list is named in a note, not headed",
        has(out, "tm: no pending tasks in legacy\n") and not has(out, "== legacy"), out)
    out = tm(root, "overview --workspace " .. root .. " +api")
    check("overview", "tag filters apply", has(out, "Open in alpha") and not has(out, "Open in beta"), out)
    out = tm(root, "overview --workspace " .. root .. " --unclaimed --not +none")
    check("overview", "claim and --not filters apply", not has(out, "Open in alpha") and has(out, "Open in beta"), out)
    out = tm(root, "overview --workspace " .. root .. " --all")
    check("overview", "--all adds completed tasks", has(out, "[c1b2c] [x] Nothing pending"), out)
end

-- ── Naming the workspace ──────────────────────────────────────────────────

do
    local out, code = tm(root, "overview")
    check("workspace", "without one, the error names both ways to set it",
        code == 1 and has(out, "--workspace") and has(out, tmp .. "/xdg/taskmark/config"), out)
    write(root .. "/.taskmarkrc", "workspace: " .. root .. "\n")
    out, code = tm(root, "overview")
    check("workspace", "a repository's own .taskmarkrc cannot set it", code == 1, out)
    os.remove(root .. "/.taskmarkrc")
    write(tmp .. "/xdg/taskmark/config", "workspace: ~" .. "/ws\n")
    out, code = tm(tmp, "overview")
    check("workspace", "read from the global configuration, with ~/ expanded", code == 0 and has(out, "== alpha"), out)
    out, code = tm(root, "overview --workspace " .. tmp .. "/nosuch")
    check("workspace", "a missing directory is an error", code == 1 and has(out, "nosuch"), out)
    write(tmp .. "/xdg/taskmark/config", "workspace: ws\n")
    out, code = tm(tmp, "overview")
    check("workspace", "a relative path in the configuration is an error", code == 1 and has(out, "absolute"), out)
    write(tmp .. "/xdg/taskmark/config", "workspace: ~" .. "/ws\n")
end

-- ── tm check-refs ─────────────────────────────────────────────────────────

do
    local active = root .. "/.tasks/active.tm.md"
    local out, code = tm(root, "check-refs")
    check("check-refs", "clean: exits 0 and says how much was checked",
        code == 0 and has(out, "All 1 citation") and has(out, "4 repositories"), out)
    check("check-refs", "a task citing an open task is not a candidate to close", not has(out, "goal1"), out)

    write(active, "# G\n\n- [ ] Goal id:goal1\n    > **Notes:** alpha:a1b2c alpha:a2b2c alpha:a3b2c alpha:a4b2c alpha:a5b2c\n")
    out, code = tm(root, "check-refs")
    check("check-refs", "finds ids in the active, future, completed and archive files", code == 0 and has(out, "All 5"), out)

    write(active, "# G\n\n- [ ] Goal id:goal1\n\n    Waits on `alpha:zz9zz`.\n\n- [ ] Finished alpha:a2b2c id:goal2\n"
        .. "    > **Notes:** and alpha:a5b2c\n\n- [x] Closed goal, alpha:a2b2c id:goal3\n\n- [ ] No citation id:goal4\n")
    out, code = tm(root, "check-refs")
    check("check-refs", "an id no task carries is reported with its place, and exits 1",
        code == 1 and has(out, ".tasks/active.tm.md:5: alpha:zz9zz names no task\n") and has(out, "1 citation of 4"), out)
    check("check-refs", "an open task whose every citation is completed is a candidate to close",
        has(out, ".tasks/active.tm.md:7: [goal2] every task it cites is completed (alpha:a2b2c, alpha:a5b2c): Finished"), out)
    check("check-refs", "completed tasks, tasks citing nothing, and tasks with a broken citation are not",
        not has(out, "[goal1]") and not has(out, "[goal3]") and not has(out, "[goal4]"), out)

    write(active, "# G\n\n- [ ] Finished alpha:a2b2c id:goal2\n")
    out, code = tm(root, "check-refs")
    check("check-refs", "a candidate to close alone exits 0", code == 0 and has(out, "[goal2]"), out)

    write(active, "# G\n\n- [ ] Pull alpha:latest, port alpha:8080 id:goal1\n")
    out, code = tm(root, "check-refs")
    check("check-refs", "a word of only letters or only digits is reported as doubtful and does not fail",
        code == 0 and has(out, "alpha:latest names no task (perhaps not a citation)") and has(out, "alpha:8080"), out)

    write(active, "# G\n\n- [ ] Goal id:goal1\n    > **Notes:** ws:goal1, then alpha:a2b2c\n")
    out = tm(root, "check-refs")
    check("check-refs", "a task's citation of itself is ignored", has(out, "[goal1] every task it cites is completed (alpha:a2b2c)"), out)

    write(root .. "/group/beta/.tasks/future.tm.md", "# F\n\n- [ ] Broken alpha:qq1qq id:b2b2c\n")
    out, code = tm(root, "check-refs")
    check("check-refs", "other repositories are not checked by default", code == 0, out)
    out, code = tm(root, "check-refs --all")
    check("check-refs", "--all checks every repository",
        code == 1 and has(out, "group/beta/.tasks/future.tm.md:3: alpha:qq1qq names no task"), out)

    tmio.mkdir_p(root .. "/other/alpha/.git")
    write(root .. "/other/alpha/.tasks/active.tm.md", "# S\n\n- [ ] Namesake id:d1b2c\n")
    write(active, "# G\n\n- [ ] Goal alpha:a1b2c and alpha:d1b2c id:goal1\n")
    out, code = tm(root, "check-refs")
    check("check-refs", "a name two repositories share is looked up in both", code == 0 and has(out, "All 2"), out)

    out, code = tm(root, "check-refs stray")
    check("check-refs", "an unexpected argument is an error", code == 1 and has(out, "stray"), out)
end

-- ── workspace-skip ────────────────────────────────────────────────────────

do
    local ws = tmp .. "/archive"
    local global = tmp .. "/xdg/taskmark/config"
    local function repo(path, id)
        tmio.mkdir_p(ws .. "/" .. path .. "/.git")
        write(ws .. "/" .. path .. "/.tasks/active.tm.md", "# S\n\n- [ ] Task of " .. path .. " id:" .. id .. "\n")
    end
    local function overview()
        local out = tm(tmp, "overview --workspace " .. tmio.shell_quote(ws))
        local paths = {}
        for path in out:gmatch("== %S+ %((.-)%)\n") do paths[#paths + 1] = path end
        return table.concat(paths, " "), out
    end
    repo("live/app", "e1b2c")
    repo("archive/app", "f1b2c")
    repo("live/app/build/copy", "g1b2c")
    write(ws .. "/live/app/.tasks/future.tm.md", "# F\n\n- [ ] After app:f1b2c id:h1b2c\n")
    local every = "archive/app live/app live/app/build/copy"

    write(global, "workspace-skip: archive build\n")
    check("skip", "named directories are not searched, at any depth, and the workspace itself is",
        overview() == "live/app", select(2, overview()))
    local out, code = tm(tmp, "check-refs --all --workspace " .. tmio.shell_quote(ws))
    check("skip", "a task only a skipped repository has is not found",
        code == 1 and has(out, "app:f1b2c names no task"), out)

    write(global, "")
    check("skip", "without the key, every repository is searched", overview() == every, select(2, overview()))
    out, code = tm(tmp, "check-refs --all --workspace " .. tmio.shell_quote(ws))
    check("skip", "without the key, the namesake's task is found", code == 0, out)

    write(tmp .. "/.taskmarkrc", "workspace-skip: archive build\n")
    check("skip", "a .taskmarkrc cannot set it", overview() == every, select(2, overview()))
    os.remove(tmp .. "/.taskmarkrc")

    os.execute("rm -rf " .. tmio.shell_quote(ws))
    local literal = { "s*r", "q?v", "[ab]", "it's", 'say"so', "x;y", "back\\slash", "$HOME" }
    local lookalike = { "star", "qav", "a", "its", "sayso", "x", "backslash", "HOME" }
    for i, dir in ipairs(literal) do repo(dir .. "/r", "j" .. i .. "b2c") end
    for i, dir in ipairs(lookalike) do repo(dir .. "/r", "k" .. i .. "b2c") end
    write(global, "workspace-skip: " .. table.concat(literal, " ") .. "\n")
    local expected = {}
    for _, dir in ipairs(lookalike) do expected[#expected + 1] = dir .. "/r" end
    table.sort(expected)
    local listed = {}
    for path in overview():gmatch("%S+") do listed[#listed + 1] = path end
    table.sort(listed)
    check("skip", "names are literal: no patterns, no shell syntax",
        table.concat(listed, " ") == table.concat(expected, " "), select(2, overview()))
end

os.execute("rm -rf " .. tmio.shell_quote(tmp))
print(string.format("Results: %d passed, %d failed, %d total", passed, failed, passed + failed))
os.exit(failed > 0 and 1 or 0)
