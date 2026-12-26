#!/usr/bin/env lua
-- tmworkspace.lua — `tm overview` and `tm check-refs`: read the task files of
-- every repository under one directory, the workspace.
--
--   tm overview [--pending|--all] [--claimed|--unclaimed] [--not TAG]... [TAG...] [--workspace DIR]
--   tm check-refs [--all] [--workspace DIR] [--tasks-dir DIR]
--
-- A citation of another repository's task is `<repo>:<id>`, <repo> being the
-- name of its directory. That is a convention of these commands, not a token
-- of the specification: nothing that selects or edits tasks reads it.

local script_dir = arg and arg[0] and arg[0]:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/?.lua;" .. script_dir .. "/../src/?.lua;" .. package.path

local tmscan   = require("tmscan")
local tmconfig = require("tmconfig")
local tmio     = require("tmio")
local tmid     = require("tmid")
local tmmutate = require("tmmutate")

local M = {}

-- ── The workspace and its repositories ────────────────────────────────────

-- The workspace directory: `given` (--workspace), else the `workspace` key of
-- the global configuration. Returns an absolute path; or nil, reason.
function M.root(given)
    local dir = given
    if not dir then
        dir = tmconfig.global_value("workspace")
        if not dir then
            return nil, "no workspace: give --workspace DIR, or set 'workspace: DIR' in " .. tmconfig.global_config_path()
        end
        dir = dir:gsub("^~/", function() return (os.getenv("HOME") or "") .. "/" end)
        if not dir:match("^/") then
            return nil, "workspace in " .. tmconfig.global_config_path() .. " must be an absolute path or start with ~/: " .. dir
        end
    end
    local real = tmio.dir_exists(dir) and tmio.realpath(dir)
    if not real then return nil, "no such workspace directory: " .. dir end
    return real
end

-- Every Git repository at or under `root` that holds its own task directory,
-- in path order: { name, path (relative to root), cfg }. A linked worktree
-- that borrows its main checkout's task directory, and a task directory
-- mounted as a worktree, are not repositories of their own here. Directories
-- below `root` named `node_modules` or in the list `skip` are not searched.
function M.repos(root, skip)
    local prune = "-name node_modules"
    for _, name in ipairs(skip or {}) do
        -- find reads -name as a pattern
        prune = prune .. " -o -name " .. tmio.shell_quote((name:gsub("[*?%[%]\\]", "\\%0")))
    end
    local dirs = {}
    -- -mindepth: the workspace is searched whatever its own name
    local p = io.popen("find " .. tmio.shell_quote(root) ..
        " -mindepth 1 \\( " .. prune .. " \\) -prune -o -name .git -prune -print 2>/dev/null")
    for git in p:lines() do dirs[#dirs + 1] = git:match("^(.*)/%.git$") end
    p:close()
    table.sort(dirs)

    local out = {}
    for _, dir in ipairs(dirs) do
        local cfg = tmconfig.resolve({ start_dir = dir })
        local tasks_dir = cfg.tasks_dir
        if not tasks_dir:match("^[/~]") then tasks_dir = dir .. "/" .. tasks_dir end
        if tasks_dir:sub(1, #dir + 1) == dir .. "/" and tmio.dir_exists(tasks_dir) then
            out[#out + 1] = {
                name = dir:match("([^/]+)$"),
                path = dir == root and "." or dir:sub(#root + 2),
                cfg = tmconfig.resolve({ start_dir = dir, tasks_dir = tasks_dir }),
            }
        end
    end
    return out
end

-- ── Citations ─────────────────────────────────────────────────────────────

-- Every citation in `text` of a task in one of the repositories named in
-- `known` (a set): { line, repo, id, doubtful }, in order. Requiring a known
-- name keeps URLs, times, and `file:line` out. A word of only letters or only
-- digits is doubtful: it may be an image tag or a port, `repo:latest`.
function M.citations_in(text, known)
    local out = {}
    for n, line in ipairs(tmscan.lines_of(text)) do
        for name, word, after in line:gmatch("%f[%w_.-]([%w_.-]+):([%w_]+)()") do
            local reserved = name == "id" or name == "git"
            local continues = line:match("^[-:/]", after) or line:match("^%.%w", after)
            if known[name] and not reserved and not continues
                and #word >= tmid.MIN_LENGTH and word:match("^[0-9a-z]+$") then
                out[#out + 1] = { line = n, repo = name, id = word,
                    doubtful = not (word:match("%d") and word:match("%a")) }
            end
        end
    end
    return out
end

-- Check the citations in every task file of the configurations `cfgs`
-- against `repos`. Returns { total, broken, doubtful, closable }: broken and
-- doubtful hold citations { path, line, repo, id } that name no task, and
-- closable the pending tasks { path, line, handle, summary, cites } all of
-- whose citations name completed tasks.
function M.check(cfgs, repos)
    local by_name = {}
    for _, r in ipairs(repos) do
        by_name[r.name] = by_name[r.name] or {}
        table.insert(by_name[r.name], r)
    end
    local statuses = {}
    -- Repositories sharing a name are searched together: identifiers are
    -- random, so one found in either is the task that was meant.
    local function status(name, id)
        if not statuses[name] then
            local paths = {}
            for _, r in ipairs(by_name[name]) do
                for _, path in ipairs(tmid.task_files(r.cfg)) do paths[#paths + 1] = path end
            end
            statuses[name] = tmid.statuses(paths)
        end
        return statuses[name][id]
    end

    local res = { total = 0, broken = {}, doubtful = {}, closable = {} }
    for _, cfg in ipairs(cfgs) do
        for _, path in ipairs(tmid.task_files(cfg)) do
            local text = tmid.read_texts({ path })[1] or ""
            local cites = {}
            for _, c in ipairs(M.citations_in(text, by_name)) do
                c.path, c.status = path, status(c.repo, c.id)
                if c.status or not c.doubtful then
                    res.total = res.total + 1
                    cites[#cites + 1] = c
                end
                if not c.status then table.insert(c.doubtful and res.doubtful or res.broken, c) end
            end

            local tasks = tmscan.tasks(tmscan.lines_of(text))
            local handles = #cites > 0 and tmmutate.handles(tasks)
            for _, t in ipairs(#cites > 0 and tasks or {}) do
                local own_id = tmid.of(t.summary)
                local names, seen, all_done = {}, {}, not t.done
                for _, c in ipairs(cites) do
                    if c.line >= t.line and c.line <= (t.payload_end or t.line) and c.id ~= own_id then
                        local name = c.repo .. ":" .. c.id
                        if c.status ~= "done" then all_done = false end
                        if not seen[name] then seen[name] = true; names[#names + 1] = name end
                    end
                end
                if all_done and #names > 0 then
                    res.closable[#res.closable + 1] = { path = path, line = t.line,
                        handle = handles[t], summary = t.summary, cites = names }
                end
            end
        end
    end
    return res
end

-- ── CLI ───────────────────────────────────────────────────────────────────

local USAGE = {
    overview = "Usage: tm overview [--pending|--all] [--claimed|--unclaimed] [--not TAG]... [TAG...] [--workspace DIR]   (TAG: +project or @context)",
    ["check-refs"] = "Usage: tm check-refs [--all] [--workspace DIR] [--tasks-dir DIR]",
}

local function plural(n, one, many)
    return n .. " " .. (n == 1 and one or many)
end

local function run_overview(opts, repos)
    local empty, headed = {}, false
    for _, r in ipairs(repos) do
        local items = tmio.file_exists(r.cfg.active_path) and tmmutate.format_list(r.cfg.active_path, opts) or {}
        if #items == 0 then
            empty[#empty + 1] = r.name
        else
            if headed then print("") end
            headed = true
            print(string.format("== %s (%s)", r.name, r.path))
            for _, item in ipairs(items) do print(item) end
        end
    end
    io.stdout:flush()
    if #empty > 0 then
        io.stderr:write(string.format("tm: no %stasks in %s\n",
            opts.filter == "all" and "" or "pending ", table.concat(empty, ", ")))
    end
    os.exit(0)
end

local function run_check_refs(opts, repos)
    local cfgs = {}
    if opts.filter == "all" then
        for _, r in ipairs(repos) do cfgs[#cfgs + 1] = r.cfg end
    else
        cfgs[1] = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
        if not tmio.dir_exists(cfgs[1].tasks_dir) then tmio.die("no such task directory: " .. cfgs[1].tasks_dir) end
    end
    local res = M.check(cfgs, repos)
    for _, c in ipairs(res.broken) do
        print(string.format("%s:%d: %s:%s names no task", c.path, c.line, c.repo, c.id))
    end
    for _, c in ipairs(res.doubtful) do
        print(string.format("%s:%d: %s:%s names no task (perhaps not a citation)", c.path, c.line, c.repo, c.id))
    end
    for _, t in ipairs(res.closable) do
        print(string.format("%s:%d: [%s] every task it cites is completed (%s): %s",
            t.path, t.line, t.handle, table.concat(t.cites, ", "), t.summary))
    end
    -- Naming how many repositories were seen shows when one is missing from
    -- the workspace: a citation of it is not recognized at all.
    local where = " (" .. plural(#repos, "repository", "repositories") .. " in the workspace)."
    if #res.broken > 0 then
        print(string.format("%s of %d %s no task%s", plural(#res.broken, "citation", "citations"), res.total,
            #res.broken == 1 and "names" or "name", where))
        os.exit(1)
    end
    print(string.format("All %s a task%s", plural(res.total, "citation names", "citations name"), where))
    os.exit(0)
end

function M.run(subcmd, args)
    local overview = subcmd == "overview"
    local opts = { filter = "pending", tags = {}, not_tags = {}, warned = {} }
    local i = 1
    while i <= #args do
        local a = args[i]
        local function value()
            i = i + 1
            if not args[i] then tmio.die(a .. " requires an argument\n" .. USAGE[subcmd]) end
            return args[i]
        end
        if a == "-h" or a == "--help" then
            print(USAGE[subcmd]); os.exit(0)
        elseif a == "--workspace" then
            opts.workspace = value()
        elseif a == "--all" then
            opts.filter = "all"
        elseif a == "--tasks-dir" and not overview then
            opts.tasks_dir = value()
        elseif a == "--pending" and overview then
            opts.filter = "pending"
        elseif a == "--not" and overview then
            table.insert(opts.not_tags, value())
        elseif (a == "--claimed" or a == "--unclaimed") and overview then
            if opts.claim_filter then tmio.die("give --claimed or --unclaimed, not both\n" .. USAGE.overview) end
            opts.claim_filter = a:sub(3)
        elseif a:match("^%-") then
            tmio.die("Unknown option: " .. a .. "\n" .. USAGE[subcmd])
        elseif overview and a:match("^[+@]") then
            table.insert(opts.tags, a)
        else
            tmio.die("Unexpected argument: " .. a .. "\n" .. USAGE[subcmd])
        end
        i = i + 1
    end

    local root, err = M.root(opts.workspace)
    if not root then tmio.die("tm " .. subcmd .. ": " .. err) end
    local skip = {}
    for name in (tmconfig.global_value("workspace-skip") or ""):gmatch("%S+") do skip[#skip + 1] = name end
    local repos = M.repos(root, skip)
    if #repos == 0 then tmio.die("tm " .. subcmd .. ": no repository with task files under " .. root) end
    if overview then run_overview(opts, repos) else run_check_refs(opts, repos) end
end

return M
