#!/usr/bin/env lua
-- tmmutate.lua — task mutations and compact listings addressed by handle
-- (SPEC-TASKMARK-07 tooling).
--
-- Subcommands:
--   tm list [--pending|--all] [--claimed|--unclaimed] [--not TAG]... [TAG...] [--tasks-dir DIR] [file...]
--   tm tree [--pending|--all] [--ascii] [--why ID] [--not TAG]... [TAG...] [--tasks-dir DIR] [file...]
--   tm next [--claim [--as NAME]] [--not TAG]... [TAG...] [--file FILE] [--tasks-dir DIR]
--   tm id [--tasks-dir DIR] [file...]
--   tm done <handle-or-pattern> [--git [REV]] [--file FILE] [--tasks-dir DIR]
--   tm move <handle-or-pattern> [--from FILE] [--to FILE] [--section SECTION] [--tasks-dir DIR]
--   tm add <task-text> [-p|--priority PRI] [--section SECTION] [--file FILE] [--tasks-dir DIR]
--   tm payload <handle-or-pattern> [--append|--replace] [--file FILE] [--tasks-dir DIR]
--
-- A task's handle is its identifier (§4.3.3, `id:k7q2x` on the task line)
-- when it has one. Otherwise it is ephemeral and never written to a file:
-- the shortest prefix (at least 4 hex digits) of the task's
-- tmscan.task_hash that is unique among the tasks of its file. `tm list`
-- prints either, and any longer prefix of the same hash resolves too.

local script_dir = arg and arg[0] and arg[0]:match("^(.*)/[^/]+$") or "."
package.path = script_dir .. "/?.lua;" .. script_dir .. "/../src/?.lua;" .. package.path

local tmscan       = require("tmscan")
local tmconfig     = require("tmconfig")
local tmio         = require("tmio")
local tmsweep_core = require("tmsweep_core")
local tmgit        = require("tmgit")
local tmid         = require("tmid")
local tmval        = require("tmval")

local M = {}

M.MIN_HANDLE = 4

-- ── File and document helpers ─────────────────────────────────────────────

local function dir_of(path)
    return path:match("^(.*)/[^/]+$") or "."
end

-- Canonical form of an existing directory (symlinks resolved), using only
-- `cd` and `pwd -P` -- no dependency on realpath(1).
local function canonical_dir(dir)
    return tmgit.realpath(dir) or dir
end

-- Canonical name of an existing file: symlinks in the name followed, then
-- its directory canonicalized.
local function canonical_file(path)
    local resolved = tmio.resolve_symlinks(path)
    return canonical_dir(dir_of(resolved)) .. "/" .. (resolved:match("([^/]+)$") or resolved)
end

local function read_file(path, warned)
    local f = io.open(path, "r")
    if not f then return nil end
    local content = f:read("*a")
    f:close()
    local lines = tmscan.lines_of(content)
    tmio.warn_indented_tasks(path, lines, warned, warned and canonical_file(path))
    return lines, tmscan.detect_newline(content)
end

local function write_lines(path, lines, nl)
    lines = tmsweep_core.normalize_blank_lines(lines)
    return tmio.write_file_atomic(path, table.concat(lines, nl) .. nl)
end

-- Whether two existing paths name the same file. Either check suffices:
-- a missed match would move a task out of a file and then overwrite it.
local function same_file(a, b)
    if a == b then return true end
    if canonical_file(a) == canonical_file(b) then return true end
    local r = os.execute("test " .. tmio.shell_quote(a) .. " -ef " .. tmio.shell_quote(b) .. " 2>/dev/null")
    return r == true or r == 0
end

-- Run fn while holding the locks of every distinct directory in `dirs`
-- (compared canonically, so two spellings of one directory are one lock),
-- acquired in sorted order so two runs can never deadlock.
local function with_locks(dirs, fn)
    local seen, sorted = {}, {}
    for _, d in ipairs(dirs) do
        local c = canonical_dir(d)
        if not seen[c] then seen[c] = true; sorted[#sorted + 1] = c end
    end
    table.sort(sorted)
    local function nest(i)
        if i > #sorted then return fn() end
        return tmio.with_lock(sorted[i], nest, i + 1)
    end
    return nest(1)
end

-- Headings in document order: { line, level, text }.
local function headings(lines)
    local out = {}
    for i = 1, #lines do
        local kind, fields = tmscan.classify(lines[i])
        if kind == "heading" then
            out[#out + 1] = { line = i, level = fields.level, text = fields.text }
        end
    end
    return out
end

-- Where a new task block goes: at the end of the named heading's own
-- content (before the next heading of any level), or of the first
-- heading's when no section is named, or at the end of a heading-less
-- file. Returns the line index to insert before, or nil, reason.
local function insertion_point(lines, section)
    local hs = headings(lines)
    local target
    if section then
        for idx, h in ipairs(hs) do
            if h.text:lower() == section:lower() then target = idx break end
        end
        if not target then
            local names = {}
            for _, h in ipairs(hs) do names[#names + 1] = h.text end
            return nil, string.format("no section '%s' (sections: %s)", section,
                #names > 0 and table.concat(names, ", ") or "none")
        end
    elseif #hs > 0 then
        target = 1
    else
        return #lines + 1
    end
    local next_h = hs[target + 1]
    local stop = next_h and next_h.line - 1 or #lines
    -- Insert after the section's last non-blank line, so blank lines that
    -- separate it from the next heading stay below the new block.
    while stop > hs[target].line and lines[stop]:match("^%s*$") do stop = stop - 1 end
    return stop + 1
end

-- Splice `block` into `lines` before index `at`, separated by blank lines.
local function splice(lines, at, block)
    local out = {}
    for i = 1, at - 1 do out[#out + 1] = lines[i] end
    if #out > 0 then out[#out + 1] = "" end
    for _, l in ipairs(block) do out[#out + 1] = l end
    if at <= #lines then out[#out + 1] = "" end
    for i = at, #lines do out[#out + 1] = lines[i] end
    return out
end

-- The last line of a task's block: its task line plus payload, without the
-- trailing blank lines tmscan counts into the payload range.
local function block_end(lines, task)
    if task.payload_start and task.payload_end then
        for i = task.payload_end, task.payload_start, -1 do
            if not lines[i]:match("^%s*$") then return i end
        end
    end
    return task.line
end

-- Where a task block goes in `lines`: directly above the task named by
-- opts.before, directly below the block of the task named by opts.after
-- (both crossing headings freely), or else as for insertion_point.
-- Returns the line index to insert before; or nil, reason, detail, where
-- detail.query is the anchor that failed to resolve.
local function placement(lines, opts)
    local anchor = opts.before or opts.after
    if not anchor then
        local at, err = insertion_point(lines, opts.section)
        return at, err
    end
    if opts.before and opts.after then return nil, "give --before or --after, not both" end
    if opts.section then return nil, "--before/--after place the task exactly; drop --section" end
    local tasks = tmscan.tasks(lines)
    local task, err, candidates = M.find_task(tasks, anchor)
    if not task then return nil, err, { candidates = candidates, handles = M.handles(tasks), query = anchor } end
    if opts.before then return task.line end
    return block_end(lines, task) + 1
end

-- ── Handles and task lookup ───────────────────────────────────────────────

-- The handle of each task, keyed by task record: its identifier when it
-- has one that no other task of the file shares, else the shortest unique
-- prefix (>= MIN_HANDLE hex digits) of its hash. Tasks with identical
-- summaries share a hash; they get the full hash and can only be told
-- apart by editing one of them.
function M.handles(tasks)
    local out = {}
    local id_count = {}
    local ids = {}
    for i, t in ipairs(tasks) do
        local id = tmid.of(t.summary)
        ids[i] = id
        if id then id_count[id] = (id_count[id] or 0) + 1 end
    end
    for i, t in ipairs(tasks) do
        local id = ids[i]
        if id and id_count[id] == 1 then
            out[t] = id
        else
            local len = M.MIN_HANDLE
            for _, o in ipairs(tasks) do
                if o ~= t and o.hash ~= t.hash then
                    local common = 0
                    while common < #t.hash and t.hash:sub(common + 1, common + 1) == o.hash:sub(common + 1, common + 1) do
                        common = common + 1
                    end
                    if common + 1 > len then len = common + 1 end
                end
            end
            out[t] = t.hash:sub(1, len)
        end
    end
    return out
end

-- Find a task in `tasks` by identifier (with or without its `id:` prefix),
-- hash prefix (>= MIN_HANDLE hex digits), or case-insensitive substring of
-- its summary; a handle may be given in [brackets]. An identifier carried
-- by several tasks is ambiguous, like a shared hash prefix.
-- Returns task; or nil, "ambiguous_hash" | "ambiguous_pattern", candidates;
-- or nil, "not_found".
function M.find_task(tasks, query)
    if not query then return nil, "not_found" end
    local q = query:gsub("^%s*%[", ""):gsub("%]%s*$", ""):gsub("^%s+", ""):gsub("%s+$", "")
    if q == "" then return nil, "not_found" end

    local id_matches = {}
    local q_id = q:gsub("^" .. tmid.PREFIX, "")
    for _, t in ipairs(tasks) do
        if tmid.of(t.summary) == q_id then id_matches[#id_matches + 1] = t end
    end
    if #id_matches == 1 then return id_matches[1] end
    if #id_matches > 1 then return nil, "ambiguous_hash", id_matches end

    if #q >= M.MIN_HANDLE and q:match("^%x+$") then
        local qh = q:lower()
        local matches = {}
        for _, t in ipairs(tasks) do
            if t.hash:sub(1, #qh) == qh then matches[#matches + 1] = t end
        end
        if #matches == 1 then return matches[1] end
        if #matches > 1 then return nil, "ambiguous_hash", matches end
        -- No hash matched: a hex-looking word may still be a pattern.
    end

    local ql = q:lower()
    local matches = {}
    for _, t in ipairs(tasks) do
        if t.summary:lower():find(ql, 1, true) then matches[#matches + 1] = t end
    end
    if #matches == 1 then return matches[1] end
    if #matches > 1 then return nil, "ambiguous_pattern", matches end
    return nil, "not_found"
end

-- Candidate lines for an ambiguity error, using handles unique in the file.
function M.format_candidates(matches, handles)
    local out = {}
    for _, t in ipairs(matches) do
        out[#out + 1] = string.format("  [%s] %s %s (line %d)",
            handles and handles[t] or t.hash, t.done and "[x]" or "[ ]", t.summary, t.line)
    end
    return table.concat(out, "\n")
end

-- Whether a task line carries every tag in `tags` and none in `not_tags`.
-- A tag is matched as a whole word anywhere on the line (§4.3.2).
local function has_tags(summary, tags, not_tags)
    local words = {}
    for word in summary:gmatch("%S+") do words[word] = true end
    for _, tag in ipairs(tags or {}) do
        if not words[tag] then return false end
    end
    for _, tag in ipairs(not_tags or {}) do
        if words[tag] then return false end
    end
    return true
end

-- `paths` plus `extra` when it is not already among them (defined below).
local with_file

-- Claimed field value for a pending task, or nil for done / unclaimed.
local function claim_of(lines, task)
    if task.done then return nil end
    local _, _, val = tmid.field(lines, task, "Claimed")
    return val
end

-- The claimed tasks each pending task conflicts with (§5.1), keyed by task:
-- { { name = "id:aaaaa", value = <Claimed value> }, ... }, absent when none.
-- A Conflicts field on either task of a pair holds for both.
local function claimed_conflicts(lines, tasks, handles)
    local claimed, cites = {}, {}
    for _, t in ipairs(tasks) do
        if not t.done then
            local value = claim_of(lines, t)
            if value then claimed[#claimed + 1] = { task = t, value = value } end
            cites[t] = {}
            for _, id in ipairs(tmid.conflicts(lines, t)) do cites[t][id] = true end
        end
    end
    local out = {}
    for t, cited in pairs(cites) do
        local own_id = tmid.of(t.summary)
        for _, c in ipairs(claimed) do
            local id = tmid.of(c.task.summary)
            if c.task ~= t and ((id and cited[id]) or (own_id and cites[c.task][own_id])) then
                out[t] = out[t] or {}
                table.insert(out[t], { name = id and (tmid.PREFIX .. id) or handles[c.task], value = c.value })
            end
        end
    end
    return out
end

-- Build an id -> "pending"|"done" map from an in-memory task list, matching
-- tmid.statuses's rule that a pending copy wins over a completed one.
local function statuses_from_tasks(tasks)
    local out = {}
    for _, t in ipairs(tasks) do
        local id = tmid.of(t.summary)
        if id and (not t.done or out[id] == nil) then
            out[id] = t.done and "done" or "pending"
        end
    end
    return out
end

-- Compact one-line-per-task listing of a file. opts.filter: "pending"
-- (default) or "all", which also shows each task's checkbox; opts.tags /
-- opts.not_tags: tags a task must / must not carry; opts.claim_filter:
-- "claimed" or "unclaimed". Returns the lines, or nil, reason.
function M.format_list(file_or_lines, opts)
    opts = opts or {}
    local lines = file_or_lines
    if type(file_or_lines) == "string" then
        lines = read_file(file_or_lines, opts.warned)
        if not lines then return nil, "no such file: " .. file_or_lines end
    end
    local tasks = tmscan.tasks(lines)
    local handles = M.handles(tasks)
    local out = {}
    for _, t in ipairs(tasks) do
        local claimed = claim_of(lines, t)
        local claim_ok = true
        if opts.claim_filter == "claimed" then
            claim_ok = not t.done and claimed ~= nil
        elseif opts.claim_filter == "unclaimed" then
            claim_ok = not t.done and claimed == nil
        end
        if not claim_ok or not has_tags(t.summary, opts.tags, opts.not_tags) then
            -- filtered out
        elseif opts.filter == "all" then
            local suffix = (not t.done and claimed) and (" (claimed: " .. claimed .. ")") or ""
            out[#out + 1] = string.format("[%s] [%s] %s%s", handles[t], t.done and "x" or " ", t.summary, suffix)
        elseif not t.done then
            local suffix = claimed and (" (claimed: " .. claimed .. ")") or ""
            out[#out + 1] = string.format("[%s] %s%s", handles[t], t.summary, suffix)
        end
    end
    return out
end

-- ── tm tree ───────────────────────────────────────────────────────────────

-- Format a top-down dependency forest (blocker -> unblocked) for `file_or_lines`.
-- Independent chains are separated by blank lines; handles are shown without
-- brackets. opts: filter ("pending"|"all"), tags, not_tags, ascii, tasks_dir,
-- warned, cfg, dep_statuses, dep_locations. Returns lines array, or nil, reason.
function M.format_tree(file_or_lines, opts)
    opts = opts or {}
    local lines = file_or_lines
    if type(file_or_lines) == "string" then
        lines = read_file(file_or_lines, opts.warned)
        if not lines then return nil, "no such file: " .. file_or_lines end
    end
    local tasks = tmscan.tasks(lines)
    local handles = M.handles(tasks)

    local cfg = opts.cfg
    local dep_locations = opts.dep_locations
    local dep_statuses = opts.dep_statuses
    if not dep_statuses then
        if dep_locations then
            dep_statuses = {}
            for id, loc in pairs(dep_locations) do dep_statuses[id] = loc.status end
        elseif type(file_or_lines) == "string" then
            cfg = cfg or tmconfig.resolve({ tasks_dir = opts.tasks_dir })
            dep_locations = tmid.locations(with_file(tmid.task_files(cfg), file_or_lines))
            dep_statuses = {}
            for id, loc in pairs(dep_locations) do dep_statuses[id] = loc.status end
        else
            dep_statuses = statuses_from_tasks(tasks)
        end
    end

    local included, by_id = {}, {}
    for _, t in ipairs(tasks) do
        local id = tmid.of(t.summary)
        local keep = (opts.filter == "all" or not t.done) and has_tags(t.summary, opts.tags, opts.not_tags)
        if keep then
            included[#included + 1] = t
            if id and not by_id[id] then by_id[id] = t end
        end
    end

    local parents, children, claimed = {}, {}, {}
    local self_dep, needs_ext, unknown_deps = {}, {}, {}
    local conflicts = claimed_conflicts(lines, tasks, handles)
    local future_roots, future_order = {}, {}
    for _, t in ipairs(included) do
        parents[t], children[t], needs_ext[t], unknown_deps[t] = {}, {}, {}, {}
        claimed[t] = claim_of(lines, t)
    end

    for _, t in ipairs(included) do
        local seen_dep = {}
        for _, dep in ipairs(tmid.depends(lines, t)) do
            if not seen_dep[dep] then
                seen_dep[dep] = true
                local target = by_id[dep]
                if target == t then
                    self_dep[t] = true
                elseif target then
                    parents[t][#parents[t] + 1] = target
                    children[target][#children[target] + 1] = t
                else
                    local st = dep_statuses[dep]
                    if st == "pending" then
                        local loc = dep_locations and dep_locations[dep]
                        if tmid.in_future(loc, cfg) then
                            needs_ext[t][#needs_ext[t] + 1] = tmid.PREFIX .. dep .. " [future]"
                            if not future_roots[dep] then
                                future_roots[dep] = {}
                                future_order[#future_order + 1] = dep
                            end
                            future_roots[dep][#future_roots[dep] + 1] = t
                        else
                            needs_ext[t][#needs_ext[t] + 1] = tmid.PREFIX .. dep
                        end
                    elseif st == nil then
                        unknown_deps[t][#unknown_deps[t] + 1] = tmid.PREFIX .. dep
                    end
                end
            end
        end
    end

    local function is_ready(t)
        if t.done or claimed[t] or self_dep[t] or conflicts[t] then return false end
        if #needs_ext[t] > 0 or #unknown_deps[t] > 0 then return false end
        for _, p in ipairs(parents[t]) do
            if not p.done then return false end
        end
        return true
    end

    local function format_node(t, extra)
        local parts = { handles[t] }
        if t.done then
            parts[#parts + 1] = "[x]"
        elseif claimed[t] then
            parts[#parts + 1] = "(claimed: " .. claimed[t] .. ")"
        elseif is_ready(t) then
            parts[#parts + 1] = "(ready)"
        end
        if conflicts[t] and not claimed[t] then
            local names = {}
            for _, c in ipairs(conflicts[t]) do names[#names + 1] = c.name end
            parts[#parts + 1] = "(conflicts: " .. table.concat(names, ", ") .. ")"
        end
        if self_dep[t] then
            parts[#parts + 1] = "(cycle!)"
        end
        if #needs_ext[t] > 0 then
            parts[#parts + 1] = "(needs: " .. table.concat(needs_ext[t], ", ") .. ")"
        end
        if #unknown_deps[t] > 0 then
            parts[#parts + 1] = "(unknown: " .. table.concat(unknown_deps[t], ", ") .. ")"
        end
        for _, note in ipairs(extra) do
            parts[#parts + 1] = "(" .. note .. ")"
        end
        parts[#parts + 1] = t.summary
        return table.concat(parts, " ")
    end

    local branch = opts.ascii and "|-- " or "├── "
    local last_branch = opts.ascii and "`-- " or "└── "
    local pipe = opts.ascii and "|   " or "│   "
    local space = "    "

    local out, expanded, in_path = {}, {}, {}

    local function walk(t, prefix, is_last, parent_task, is_root)
        local lead = is_root and "" or (prefix .. (is_last and last_branch or branch))
        if in_path[t] then
            out[#out + 1] = lead .. format_node(t, { "cycle!" })
            return
        end
        if not is_root and expanded[t] then
            out[#out + 1] = lead .. format_node(t, { "see above" })
            return
        end
        local extra = {}
        if is_root and #parents[t] > 0 then
            -- Second-pass entry point for a cycle: show its unmet blockers.
            local unmet = {}
            for _, p in ipairs(parents[t]) do
                if not p.done then
                    unmet[#unmet + 1] = tmid.PREFIX .. (tmid.of(p.summary) or handles[p])
                end
            end
            if #unmet > 0 then
                extra[#extra + 1] = "needs: " .. table.concat(unmet, ", ")
            end
        elseif not is_root and #parents[t] > 1 then
            local others = {}
            for _, p in ipairs(parents[t]) do
                if p ~= parent_task and not p.done and not in_path[p] then
                    others[#others + 1] = tmid.PREFIX .. (tmid.of(p.summary) or handles[p])
                end
            end
            if #others > 0 then
                extra[#extra + 1] = "also needs: " .. table.concat(others, ", ")
            end
        end
        out[#out + 1] = lead .. format_node(t, extra)
        expanded[t] = true
        in_path[t] = true
        local child_prefix = is_root and "" or (prefix .. (is_last and space or pipe))
        local kids = children[t]
        for idx, c in ipairs(kids) do
            walk(c, child_prefix, idx == #kids, t, false)
        end
        in_path[t] = nil
    end

    for _, t in ipairs(included) do
        if #parents[t] == 0 then
            if #out > 0 then out[#out + 1] = "" end
            walk(t, "", true, nil, true)
        end
    end
    for _, t in ipairs(included) do
        if not expanded[t] then
            if #out > 0 then out[#out + 1] = "" end
            walk(t, "", true, nil, true)
        end
    end
    if #future_order > 0 then
        if #out > 0 then out[#out + 1] = "" end
        for _, dep in ipairs(future_order) do
            local seen_blocked, queue, head, count = {}, {}, 1, 0
            for _, r in ipairs(future_roots[dep]) do
                if not seen_blocked[r] then
                    seen_blocked[r] = true
                    queue[#queue + 1] = r
                    count = count + 1
                end
            end
            while head <= #queue do
                local cur = queue[head]
                head = head + 1
                for _, ch in ipairs(children[cur]) do
                    if not ch.done and not seen_blocked[ch] then
                        seen_blocked[ch] = true
                        queue[#queue + 1] = ch
                        count = count + 1
                    end
                end
            end
            out[#out + 1] = string.format("%d %s blocked behind %s%s (pending in %s)",
                count, count == 1 and "task is" or "tasks are", tmid.PREFIX, dep,
                dep_locations[dep].path:match("([^/]+)$"))
        end
    end
    return out
end

-- Explain where every dependency of `id_or_handle` in `file_or_lines` comes
-- from (line number, whether from a continuation line, and target status/file).
function M.format_why(file_or_lines, id_or_handle, opts)
    opts = opts or {}
    local lines = file_or_lines
    if type(file_or_lines) == "string" then
        lines = read_file(file_or_lines, opts.warned)
        if not lines then return nil, "no such file: " .. file_or_lines end
    end
    local tasks = tmscan.tasks(lines)
    local handles = M.handles(tasks)
    local query = id_or_handle:gsub("^" .. tmid.PREFIX, "")
    local target
    for _, t in ipairs(tasks) do
        local tid = tmid.of(t.summary)
        if tid == query or handles[t] == id_or_handle then
            target = t
            break
        end
    end
    if not target then
        return nil, "no task matching '" .. id_or_handle .. "'"
    end

    local dep_locations = opts.dep_locations
    if not dep_locations then
        if type(file_or_lines) == "string" then
            local cfg = opts.cfg or tmconfig.resolve({ tasks_dir = opts.tasks_dir })
            dep_locations = tmid.locations(with_file(tmid.task_files(cfg), file_or_lines))
        else
            dep_locations = {}
            for _, t in ipairs(tasks) do
                local tid = tmid.of(t.summary)
                if tid and (not t.done or not dep_locations[tid]) then
                    dep_locations[tid] = { status = t.done and "done" or "pending", path = nil, line = t.line }
                end
            end
        end
    end

    local out = { string.format("[%s] %s", handles[target], target.summary) }
    local sources = tmid.depend_sources(lines, target)
    if #sources == 0 then
        out[#out + 1] = "  (no dependencies)"
        return out
    end
    for _, s in ipairs(sources) do
        local loc = dep_locations[s.id]
        local status_desc
        if not loc then
            status_desc = "unknown"
        elseif loc.status == "done" then
            status_desc = "done"
        elseif loc.path then
            local base = loc.path:match("([^/]+)$") or loc.path
            status_desc = "pending in " .. base
        else
            status_desc = "pending"
        end
        local where
        if s.continuation then
            where = string.format("line %d (continuation of Depends at line %d): %s", s.line, s.start_line, s.text)
        else
            where = string.format("line %d: %s", s.line, s.text)
        end
        out[#out + 1] = string.format("  depends on %s%s (%s) <- %s", tmid.PREFIX, s.id, status_desc, where)
    end
    return out
end

-- ── tm done ───────────────────────────────────────────────────────────────

local FIELD = "^    > %*%*[A-Za-z][A-Za-z0-9_%-]*:%*%*"

-- Stamp or replace a labeled field in a task's payload (§4.4.2).
-- An existing field is replaced in place; a new one joins the leading
-- run of labeled fields, inserting a blank line before freeform content
-- directly beneath the task line (V11).
local function stamp_field(lines, task, key, value)
    local stamp = "    > **" .. key .. ":** " .. value
    local existing_start, existing_end = tmid.field(lines, task, key)
    if existing_start then
        for k = existing_end, existing_start + 1, -1 do table.remove(lines, k) end
        lines[existing_start] = stamp
        return
    end
    local last = block_end(lines, task)
    local at = task.line + 1
    while at <= last and (lines[at]:match(FIELD) or
            (at > task.line + 1 and lines[at]:match("^    > ") and lines[at - 1]:match("^    > "))) do
        at = at + 1
    end
    table.insert(lines, at, stamp)
    local after = lines[at + 1]
    if at == task.line + 1 and after and at + 1 <= last + 1 and after:match("^    ")
        and not after:match("^    > ") then
        table.insert(lines, at + 1, "")
    end
end

-- Remove a named labeled field and its continuation lines from a task's
-- payload. Also removes a blank line left directly beneath the task line
-- before remaining payload content. Returns true if removed, false if absent.
-- Remove every labeled field named `key` and its continuation lines from a
-- task's payload. Also removes a blank line left directly beneath the task
-- line before remaining payload content. Returns true if any were removed.
local function remove_field(lines, task, key)
    local matches = tmid.fields(lines, task, key)
    if #matches == 0 then return false end
    local total_removed = 0
    for idx = #matches, 1, -1 do
        local start_line, end_line = matches[idx].start_line, matches[idx].end_line
        local removed = end_line - start_line + 1
        for k = end_line, start_line, -1 do table.remove(lines, k) end
        if start_line == task.line + 1 and lines[start_line] == ""
            and lines[start_line + 1] and lines[start_line + 1]:match("^    ") then
            table.remove(lines, start_line)
            removed = removed + 1
        end
        total_removed = total_removed + removed
    end
    if task.payload_end then
        task.payload_end = task.payload_end - total_removed
        if task.payload_end < task.payload_start then
            task.payload_start, task.payload_end = nil, nil
        end
    end
    return true
end

-- Mark a pending task done and stamp its Completed field. opts: file |
-- tasks_dir, query, git_sha, date (default: today, local time).
-- Returns true, task; or false, reason, detail.
function M.done(opts)
    local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
    local file = opts.file or cfg.active_path

    return tmio.with_lock(dir_of(file), function()
        local lines, nl = read_file(file)
        if not lines then return false, "no such file: " .. file end

        local tasks = tmscan.tasks(lines)
        local handles = M.handles(tasks)
        local pending = {}
        for _, t in ipairs(tasks) do
            if not t.done then pending[#pending + 1] = t end
        end

        local task, err, candidates = M.find_task(pending, opts.query)
        if not task then
            if err == "not_found" then
                local done_match = M.find_task(tasks, opts.query)
                if done_match then return false, "already_completed", { task = done_match, handles = handles } end
            end
            return false, err, { candidates = candidates, handles = handles }
        end

        lines[task.line] = lines[task.line]:gsub("^%- %[ %]", "- [x]", 1)

        remove_field(lines, task, "Claimed")
        local value = opts.date or os.date("%Y-%m-%d")
        if opts.git_sha then value = value .. " git:" .. opts.git_sha end
        stamp_field(lines, task, "Completed", value)

        local ok, werr = write_lines(file, lines, nl)
        if not ok then return false, werr end
        return true, task, handles
    end)
end

-- ── tm claim and tm release ──────────────────────────────────────────────

-- Resolve and validate the claimant: --as NAME, else $TM_CLAIMANT, else
-- the current branch of the working directory, else nil (date alone).
local function resolve_claimant(as_opt)
    local name = as_opt
    if name == nil then
        local env = os.getenv("TM_CLAIMANT")
        if env and env ~= "" then name = env end
    end
    if name == nil then
        name = tmgit.branch(".")
    end
    if not name or name == "" then return "" end
    if name:match("[\r\n]") then return nil, "claimant cannot contain a newline" end
    if name:match("%*%*[A-Za-z][A-Za-z0-9_%-]*:%*%*") then
        return nil, "claimant cannot contain a labeled-field marker (**Key:**)"
    end
    return name
end

-- Stamp a Claimed field on a pending task under the lock. Refuses a task
-- that is claimed, or that conflicts with a claimed one, unless opts.force
-- is set. opts: file | tasks_dir, query, as, force, date (default: today,
-- local time).
function M.claim(opts)
    local claimant, cerr = resolve_claimant(opts.as)
    if not claimant then return false, cerr end

    local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
    local file = opts.file or cfg.active_path

    return tmio.with_lock(dir_of(file), function()
        local lines, nl = read_file(file)
        if not lines then return false, "no such file: " .. file end

        local tasks = tmscan.tasks(lines)
        local handles = M.handles(tasks)
        local pending = {}
        for _, t in ipairs(tasks) do
            if not t.done then pending[#pending + 1] = t end
        end

        local task, err, candidates = M.find_task(pending, opts.query)
        if not task then
            if err == "not_found" then
                local done_match = M.find_task(tasks, opts.query)
                if done_match then return false, "already_completed", { task = done_match, handles = handles } end
            end
            return false, err, { candidates = candidates, handles = handles }
        end

        local existing_start, _, existing_val = tmid.field(lines, task, "Claimed")
        if existing_start and not opts.force then
            return false, "already_claimed", { task = task, handles = handles, value = existing_val }
        end
        local conflicts = claimed_conflicts(lines, tasks, handles)[task]
        if conflicts and not opts.force then
            return false, "conflicts", { task = task, handles = handles, conflicts = conflicts }
        end

        local value = (opts.date or os.date("%Y-%m-%d")) .. (claimant ~= "" and (" " .. claimant) or "")
        stamp_field(lines, task, "Claimed", value)

        local ok, werr = write_lines(file, lines, nl)
        if not ok then return false, werr end
        return true, task, handles
    end)
end

-- Remove a Claimed field from a pending task under the lock. opts: file |
-- tasks_dir, query, as, force. Refuses to drop another session's claim
-- unless opts.force is set; a claim with no holder name can be released by
-- anyone.
function M.release(opts)
    local claimant
    if not opts.force then
        local cerr
        claimant, cerr = resolve_claimant(opts.as)
        if not claimant then return false, cerr end
    end

    local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
    local file = opts.file or cfg.active_path

    return tmio.with_lock(dir_of(file), function()
        local lines, nl = read_file(file)
        if not lines then return false, "no such file: " .. file end

        local tasks = tmscan.tasks(lines)
        local handles = M.handles(tasks)
        local pending = {}
        for _, t in ipairs(tasks) do
            if not t.done then pending[#pending + 1] = t end
        end

        local task, err, candidates = M.find_task(pending, opts.query)
        if not task then
            if err == "not_found" then
                local done_match = M.find_task(tasks, opts.query)
                if done_match then return false, "already_completed", { task = done_match, handles = handles } end
            end
            return false, err, { candidates = candidates, handles = handles }
        end

        local existing_start, _, existing_val = tmid.field(lines, task, "Claimed")
        if not existing_start then
            return false, "not_claimed", { task = task, handles = handles }
        end
        if not opts.force then
            local holder = existing_val:match("^%d%d%d%d%-%d%d%-%d%d%s+(.+)$")
            holder = holder and holder:match("^(.-)%s*$")
            if holder and holder ~= "" and holder ~= claimant then
                return false, "already_claimed", { task = task, handles = handles, value = existing_val }
            end
        end

        remove_field(lines, task, "Claimed")

        local ok, werr = write_lines(file, lines, nl)
        if not ok then return false, werr end
        return true, task, handles
    end)
end

-- ── tm move ───────────────────────────────────────────────────────────────

-- The tasks of the document at `path`, or nil when it cannot be read.
local function tasks_of(path, warned)
    local lines = read_file(path, warned)
    return lines and tmscan.tasks(lines)
end

-- The document a move with no --from takes its task from: future.tm.md,
-- unless the task is not there but is in active.tm.md. Returns the path
-- and the paths that were searched.
local function infer_source(cfg, query, warned)
    local function matches(path)
        local tasks = tasks_of(path, warned)
        if not tasks then return false end
        local task, reason = M.find_task(tasks, query)
        return task ~= nil or reason ~= "not_found"
    end
    local searched = { cfg.future_path, cfg.active_path }
    if not matches(cfg.future_path) and matches(cfg.active_path) then
        return cfg.active_path, searched
    end
    return cfg.future_path, searched
end

-- The document a move with no --to puts the task in: the one holding the
-- --before/--after anchor when exactly one of active.tm.md and
-- future.tm.md does, else active.tm.md.
local function infer_destination(cfg, anchor, warned)
    if not anchor then return cfg.active_path end
    local holders = {}
    for _, path in ipairs({ cfg.active_path, cfg.future_path }) do
        local tasks = tasks_of(path, warned)
        if tasks and (M.find_task(tasks, anchor)) then holders[#holders + 1] = path end
    end
    return #holders == 1 and holders[1] or cfg.active_path
end

-- Move a task (with its payload) from one document to another, or to
-- another section of the same document, or directly before or after a
-- named task (opts.before / opts.after). The destination is written first,
-- so an interrupted move leaves a duplicate rather than losing the task.
-- Without opts.from the task is taken from future.tm.md, else active.tm.md;
-- without opts.to it goes to the document holding the anchor, else
-- active.tm.md. Returns true, task, handles, {from=, to=, same=}.
function M.move(opts)
    if opts.before and opts.after then
        return false, "give --before or --after, not both"
    end
    if (opts.before or opts.after) and opts.section then
        return false, "--before/--after place the task exactly; drop --section"
    end

    local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
    local anchor = opts.before or opts.after
    local warned = {}
    local from, searched = opts.from, { opts.from }
    if not from then from, searched = infer_source(cfg, opts.query, warned) end
    local to = opts.to or infer_destination(cfg, anchor, warned)

    return with_locks({ dir_of(from), dir_of(to) }, function()
        local src, src_nl = read_file(from, warned)
        if not src then return false, "no such file: " .. from end
        local same = same_file(from, to)
        local dest, dest_nl
        if same then
            dest, dest_nl = src, src_nl
        else
            dest, dest_nl = read_file(to, warned)
            if not dest then return false, "no such file: " .. to end
        end

        local tasks = tmscan.tasks(src)
        local handles = M.handles(tasks)
        local task, err, candidates = M.find_task(tasks, opts.query)
        if not task then
            return false, err, { candidates = candidates, handles = handles,
                searched = searched, inferred = not opts.from }
        end

        if same and not (opts.from or opts.to or anchor or opts.section) then
            return false, "task is already in " .. to .. "; give --to, --section, --before or --after"
        end
        if same and anchor then
            local anchor_task, aerr, acands = M.find_task(tasks, anchor)
            if not anchor_task then
                return false, aerr, { candidates = acands, handles = handles,
                    query = anchor, searched = { to } }
            end
            if anchor_task == task then
                return false, "cannot place a task relative to itself"
            end
        end

        local last = block_end(src, task)
        local block, rest = {}, {}
        for i = 1, #src do
            if i >= task.line and i <= last then block[#block + 1] = src[i]
            else rest[#rest + 1] = src[i] end
        end

        if same then
            local at, aerr, adetail = placement(rest, opts)
            if not at then return false, adetail and aerr or (aerr .. " in " .. to), adetail end
            local ok, werr = write_lines(to, splice(rest, at, block), dest_nl)
            if not ok then return false, werr end
            return true, task, handles, { from = from, to = to, same = true }
        end

        local at, aerr, adetail = placement(dest, opts)
        if not at then
            if adetail then adetail.searched = adetail.searched or { to } end
            return false, adetail and aerr or (aerr .. " in " .. to), adetail
        end
        local ok, werr = write_lines(to, splice(dest, at, block), dest_nl)
        if not ok then return false, werr end
        ok, werr = write_lines(from, rest, src_nl)
        if not ok then return false, werr end
        return true, task, handles, { from = from, to = to, same = false }
    end)
end

-- ── tm add ────────────────────────────────────────────────────────────────

-- `paths` plus `extra` when it is not already among them.
with_file = function(paths, extra)
    for _, p in ipairs(paths) do
        if p == extra or same_file(p, extra) then return paths end
    end
    paths[#paths + 1] = extra
    return paths
end

-- Add a pending task to an existing document, stamped with an identifier
-- unused in any task file unless its text already carries one. opts: text,
-- priority, section | before | after, file | tasks_dir, generate (identifier source, for
-- tests). Returns true, task-ish; or false, reason.
function M.add(opts)
    local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
    local file = opts.file or cfg.active_path

    local text = tmscan.task_summary(opts.text or "")
    if text == "" then return false, "empty task text" end
    if opts.priority then
        local pri = opts.priority:match("^%(?([A-Za-z])%)?$")
        if not pri then return false, "priority must be a single letter A-Z: " .. opts.priority end
        if not text:match("^%([A-Z]%) ") then text = "(" .. pri:upper() .. ") " .. text end
    end

    return tmio.with_lock(dir_of(file), function()
        local lines, nl = read_file(file)
        if not lines then return false, "no such file: " .. file end
        local at, aerr, adetail = placement(lines, opts)
        if not at then return false, adetail and aerr or (aerr .. " in " .. file), adetail end
        local texts = tmid.read_texts(with_file(tmid.task_files(cfg), file))
        local supplied = tmid.of(text)
        if supplied then
            if tmid.taken(supplied, texts) then
                return false, tmid.PREFIX .. supplied .. " is already in use in the task files"
            end
        else
            local id, ierr = tmid.fresh(texts, opts.generate)
            if not id then return false, ierr end
            text = text .. " " .. tmid.PREFIX .. id
        end
        local task_line = "- [ ] " .. text
        local new_lines = tmsweep_core.normalize_blank_lines(splice(lines, at, { task_line }))
        local ok, werr = write_lines(file, new_lines, nl)
        if not ok then return false, werr end

        local after = tmscan.tasks(new_lines)
        local handles = M.handles(after)
        for _, t in ipairs(after) do
            if t.summary == text then return true, t, handles end
        end
        return true, { hash = tmscan.task_hash(task_line), summary = text }, nil
    end)
end

-- ── tm id ─────────────────────────────────────────────────────────────────

-- Stamp an identifier on every pending task that lacks one. Completed
-- tasks are never touched: their text is a record. opts: files (default:
-- the active and future files) | tasks_dir, generate.
-- Returns true, stamped { file, id, summary }, duplicates (tmid.duplicates
-- over every task file); or false, reason.
function M.stamp(opts)
    opts = opts or {}
    local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
    local files = opts.files
    if not files then
        files = {}
        for _, path in ipairs({ cfg.active_path, cfg.future_path }) do
            if tmio.file_exists(path) then files[#files + 1] = path end
        end
    end
    local dirs = {}
    for _, f in ipairs(files) do dirs[#dirs + 1] = dir_of(f) end

    return with_locks(dirs, function()
        local all = tmid.task_files(cfg)
        for _, f in ipairs(files) do with_file(all, f) end
        local texts = tmid.read_texts(all)

        -- Draw every identifier before writing anything, so a failed draw
        -- leaves all files as they were.
        local stamped, rewrites = {}, {}
        for _, file in ipairs(files) do
            local lines, nl = read_file(file)
            if not lines then return false, "no such file: " .. file end
            local changed = false
            for _, t in ipairs(tmscan.tasks(lines)) do
                if not t.done and not tmid.of(t.summary) then
                    local id, err = tmid.fresh(texts, opts.generate)
                    if not id then return false, err end
                    texts[#texts + 1] = tmid.PREFIX .. id
                    lines[t.line] = lines[t.line]:gsub("%s+$", "") .. " " .. tmid.PREFIX .. id
                    stamped[#stamped + 1] = { file = file, id = id, summary = tmscan.task_summary(lines[t.line]) }
                    changed = true
                end
            end
            if changed then rewrites[#rewrites + 1] = { file = file, lines = lines, nl = nl } end
        end
        for _, r in ipairs(rewrites) do
            local ok, werr = write_lines(r.file, r.lines, r.nl)
            if not ok then return false, werr end
        end
        return true, stamped, tmid.duplicates(all)
    end)
end

-- ── tm payload ────────────────────────────────────────────────────────────

-- A task's payload lines without the four-space payload indent.
local function payload_of(lines, task)
    local out = {}
    for i = task.line + 1, block_end(lines, task) do
        out[#out + 1] = lines[i]:match("^%s*$") and "" or lines[i]:sub(5)
    end
    return out
end

-- `text` (payload content, unindented) as payload lines, without leading
-- and trailing blank lines; also the number of leading lines dropped.
local function payload_lines(text)
    local raw = tmscan.lines_of(text)
    local first, last = 1, #raw
    while first <= last and raw[first]:match("^%s*$") do first = first + 1 end
    while last >= first and raw[last]:match("^%s*$") do last = last - 1 end
    local out = {}
    for i = first, last do
        out[#out + 1] = raw[i] == "" and "" or ("    " .. raw[i])
    end
    return out, first - 1
end

-- Print, append to, or replace a task's payload. opts: query, file |
-- tasks_dir, mode ("append" | "replace"; nil reads), text (the new payload
-- content, unindented, as `tm dedent` emits it). Without opts.file the task
-- is looked for in active.tm.md, then future.tm.md. The task with its new
-- payload must pass validation, so a write can never break the document.
-- Returns true, task, handles, payload (the task's unindented payload
-- lines when reading); or false, reason, detail.
function M.payload(opts)
    local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
    local files = opts.file and { opts.file } or { cfg.active_path, cfg.future_path }

    local function run()
        local file, lines, nl, task, handles, failure
        local readable = false
        for _, path in ipairs(files) do
            local path_lines, path_nl = read_file(path)
            if path_lines then
                readable = true
                local tasks = tmscan.tasks(path_lines)
                local found, err, candidates = M.find_task(tasks, opts.query)
                if found or err ~= "not_found" then
                    file, lines, nl, task, handles = path, path_lines, path_nl, found, M.handles(tasks)
                    if not found then failure = { err, { candidates = candidates, handles = handles } } end
                    break
                end
            end
        end
        if not readable then return false, "no such file: " .. files[1] end
        if failure then return false, failure[1], failure[2] end
        if not task then return false, "not_found", { searched = files } end
        if not opts.mode then return true, task, handles, payload_of(lines, task) end

        local new, dropped = payload_lines(opts.text or "")
        if #new == 0 then return false, "the new payload on standard input is empty; nothing written" end

        local last = block_end(lines, task)
        local block = { lines[task.line] }
        if opts.mode == "append" and last > task.line then
            for i = task.line + 1, last do block[#block + 1] = lines[i] end
            block[#block + 1] = ""
        end
        local kept = #block
        local errors_before = #tmval.validate_lines(block)
        for _, l in ipairs(new) do block[#block + 1] = l end
        local errors = tmval.validate_lines(block)
        if #errors > errors_before then
            local msgs = {}
            for _, e in ipairs(errors) do
                local where = e.line > kept and ("stdin:" .. (e.line - kept + dropped))
                    or (file .. ":" .. (task.line + e.line - 1))
                msgs[#msgs + 1] = string.format("  %s: [%s] %s", where, e.rule, e.msg)
            end
            return false, "the payload would not be valid; nothing written:\n" .. table.concat(msgs, "\n")
        end

        local out = {}
        for i = 1, task.line - 1 do out[#out + 1] = lines[i] end
        for _, l in ipairs(block) do out[#out + 1] = l end
        for i = last + 1, #lines do out[#out + 1] = lines[i] end
        local ok, werr = write_lines(file, out, nl)
        if not ok then return false, werr end
        return true, task, handles
    end

    if not opts.mode then return run() end
    local dirs = {}
    for _, path in ipairs(files) do dirs[#dirs + 1] = dir_of(path) end
    return with_locks(dirs, run)
end

-- ── tm tag ────────────────────────────────────────────────────────────────

local function is_valid_tag(t)
    return type(t) == "string" and t:match("^[+@]%S+$") ~= nil and not t:find("`", 1, true)
end

-- Mark byte positions in `s` that lie inside CommonMark inline code spans.
local function code_span_mask(s)
    local mask = {}
    local i, n = 1, #s
    while i <= n do
        if s:byte(i) == 96 then -- '`'
            local j = i
            while j <= n and s:byte(j) == 96 do j = j + 1 end
            local run = j - i
            -- Find a matching closing run of exact length `run`.
            local k = j
            local close_end = nil
            while k <= n do
                if s:byte(k) == 96 then
                    local m = k
                    while m <= n and s:byte(m) == 96 do m = m + 1 end
                    if m - k == run then
                        close_end = m - 1
                        break
                    end
                    k = m
                else
                    k = k + 1
                end
            end
            if close_end then
                for p = i, close_end do mask[p] = true end
                i = close_end + 1
            else
                i = j
            end
        else
            i = i + 1
        end
    end
    return mask
end

local function tokenize_desc(desc)
    local mask = code_span_mask(desc)
    local tokens = {}
    local i, n = 1, #desc
    while i <= n do
        local s, e = desc:find("%S+", i)
        if not s then break end
        local in_code = false
        for p = s, e do
            if mask[p] then in_code = true; break end
        end
        tokens[#tokens + 1] = { text = desc:sub(s, e), s = s, e = e, in_code = in_code }
        i = e + 1
    end
    return tokens
end

-- Apply add/remove tag edits to a task line. Only tokens outside inline code
-- spans are considered. Returns new_line, changed, notes; or nil, err.
local function apply_tags(line, add_tags, remove_tags)
    for _, t in ipairs(add_tags or {}) do
        if not is_valid_tag(t) then
            return nil, "invalid tag '" .. tostring(t) .. "' (expected +TAG or @TAG)"
        end
    end
    for _, t in ipairs(remove_tags or {}) do
        if not is_valid_tag(t) then
            return nil, "invalid tag '" .. tostring(t) .. "' (expected +TAG or @TAG)"
        end
    end

    local prefix, desc = line:match("^(%- %[[ x]%] %([A-Z]%) )(.*)$")
    if not prefix then
        prefix, desc = line:match("^(%- %[[ x]%] )(.*)$")
    end
    if not prefix then
        return nil, "line is not a task"
    end

    local tokens = tokenize_desc(desc)
    local drop = {}
    local notes = {}
    local changed = false

    for _, tag in ipairs(remove_tags or {}) do
        local found = false
        for idx, tok in ipairs(tokens) do
            if not tok.in_code and tok.text == tag then
                drop[idx] = true
                found = true
                changed = true
            end
        end
        if not found then
            notes[#notes + 1] = tag .. " is not present"
        end
    end

    local new_desc = desc
    if next(drop) then
        -- Reconstruct by removing dropped tokens along with one adjacent space.
        local pieces = {}
        local cursor = 1
        local first_kept = true
        for idx, tok in ipairs(tokens) do
            if not drop[idx] then
                if first_kept then
                    pieces[#pieces + 1] = tok.text
                    first_kept = false
                else
                    pieces[#pieces + 1] = desc:sub(cursor, tok.e)
                end
                cursor = tok.e + 1
            else
                cursor = tok.e + 1
            end
        end
        new_desc = table.concat(pieces)
    end

    -- Check presence against the tokens remaining after removals.
    local remaining = tokenize_desc(new_desc)
    local present = {}
    for _, tok in ipairs(remaining) do
        if not tok.in_code then present[tok.text] = true end
    end

    local to_add = {}
    for _, tag in ipairs(add_tags or {}) do
        if present[tag] then
            notes[#notes + 1] = tag .. " is already present"
        else
            present[tag] = true
            to_add[#to_add + 1] = tag
            changed = true
        end
    end

    if #to_add > 0 then
        local add_str = table.concat(to_add, " ")
        local last = remaining[#remaining]
        if last and not last.in_code and last.text:match("^" .. tmid.PREFIX .. "[0-9a-z]+$") then
            local before = new_desc:sub(1, last.s - 1):gsub("%s+$", "")
            local after = new_desc:sub(last.s)
            if before == "" then
                new_desc = add_str .. " " .. after
            else
                new_desc = before .. " " .. add_str .. " " .. after
            end
        elseif new_desc == "" then
            new_desc = add_str
        else
            new_desc = new_desc .. " " .. add_str
        end
    end

    return prefix .. new_desc, changed, notes
end

-- Add and/or remove +project/@context tags on a task's own line under the
-- directory lock. opts: query, file | tasks_dir, add, remove.
-- Returns true, task, handles, new_line, changed, notes; or false, reason, detail.
function M.tag(opts)
    local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
    local files = opts.file and { opts.file } or { cfg.active_path, cfg.future_path }
    local dirs = {}
    for _, path in ipairs(files) do dirs[#dirs + 1] = dir_of(path) end

    return with_locks(dirs, function()
        local file, lines, nl, task, handles, failure
        local readable = false
        for _, path in ipairs(files) do
            local path_lines, path_nl = read_file(path)
            if path_lines then
                readable = true
                local tasks = tmscan.tasks(path_lines)
                local found, err, candidates = M.find_task(tasks, opts.query)
                if found or err ~= "not_found" then
                    file, lines, nl, task, handles = path, path_lines, path_nl, found, M.handles(tasks)
                    if not found then failure = { err, { candidates = candidates, handles = handles } } end
                    break
                end
            end
        end
        if not readable then return false, "no such file: " .. files[1] end
        if failure then return false, failure[1], failure[2] end
        if not task then return false, "not_found", { searched = files } end

        local new_line, changed, notes = apply_tags(lines[task.line], opts.add, opts.remove)
        if not new_line then return false, changed end
        if not changed then return true, task, handles, new_line, false, notes end

        local last = block_end(lines, task)
        local orig_block, new_block = { lines[task.line] }, { new_line }
        for i = task.line + 1, last do
            orig_block[#orig_block + 1] = lines[i]
            new_block[#new_block + 1] = lines[i]
        end
        local errors_before = #tmval.validate_lines(orig_block)
        local errors = tmval.validate_lines(new_block)
        if #errors > errors_before then
            local msgs = {}
            for _, e in ipairs(errors) do
                msgs[#msgs + 1] = string.format("  %s:%d: [%s] %s", file, task.line + e.line - 1, e.rule, e.msg)
            end
            return false, "the task line would not be valid; nothing written:\n" .. table.concat(msgs, "\n")
        end

        lines[task.line] = new_line
        local ok, werr = write_lines(file, lines, nl)
        if not ok then return false, werr end
        return true, task, handles, new_line, true, notes
    end)
end

-- ── tm next ───────────────────────────────────────────────────────────────

-- ── tm search ─────────────────────────────────────────────────────────────

-- Tasks in `files` whose task line or payload contains `text` (literal,
-- case-insensitive). opts: filter ("pending"|"all"), tags, not_tags.
-- Returns output lines, or nil, reason.
function M.search(files, text, opts)
    opts = opts or {}
    local needle = text:lower()
    local out = {}
    for _, f in ipairs(files) do
        local lines = read_file(f, opts.warned)
        if not lines then return nil, "no such file: " .. f end
        local tasks = tmscan.tasks(lines)
        local handles = M.handles(tasks)
        for _, t in ipairs(tasks) do
            if (opts.filter == "all" or not t.done) and has_tags(t.summary, opts.tags, opts.not_tags) then
                local hits = {}
                for i = t.line, block_end(lines, t) do
                    if lines[i]:lower():find(needle, 1, true) then hits[#hits + 1] = i end
                end
                if #hits > 0 then
                    local mark = opts.filter == "all" and (t.done and " [x]" or " [ ]") or ""
                    out[#out + 1] = string.format("[%s]%s %s  (%s:%d)", handles[t], mark, t.summary, f, t.line)
                    for _, i in ipairs(hits) do
                        if i ~= t.line then
                            local l = lines[i]:gsub("^%s+", "")
                            if #l > 160 then l = l:sub(1, 157) .. "..." end
                            out[#out + 1] = string.format("    %s:%d: %s", f, i, l)
                        end
                    end
                end
            end
        end
    end
    return out
end

local function select_next(lines, file, cfg, opts)
    local tasks = tmscan.tasks(lines)
    local handles = M.handles(tasks)
    local locs = tmid.locations(with_file(tmid.task_files(cfg), file))
    local warnings, stalls = {}, {}
    local ready_list = {}
    local order = {}
    local claimed_skipped = 0
    local conflicts = claimed_conflicts(lines, tasks, handles)
    for idx, t in ipairs(tasks) do
        if not t.done and has_tags(t.summary, opts.tags, opts.not_tags) then
            if claim_of(lines, t) then
                claimed_skipped = claimed_skipped + 1
            else
                local ready = true
                for _, dep in ipairs(tmid.depends(lines, t)) do
                    local loc = locs[dep]
                    if loc == nil then
                        warnings[#warnings + 1] = string.format("[%s] depends on %s%s, which names no task",
                            handles[t], tmid.PREFIX, dep)
                    elseif tmid.in_future(loc, cfg) then
                        stalls[#stalls + 1] = string.format(
                            "[%s] waits on %s%s, which is pending in %s; promote it with tm move or drop the dependency",
                            handles[t], tmid.PREFIX, dep, loc.path:match("([^/]+)$"))
                    end
                    if not (loc and loc.status == "done") then ready = false end
                end
                for _, id in ipairs(tmid.conflicts(lines, t)) do
                    if locs[id] == nil then
                        warnings[#warnings + 1] = string.format("[%s] conflicts with %s%s, which names no task",
                            handles[t], tmid.PREFIX, id)
                    end
                end
                if ready and conflicts[t] then
                    ready = false
                    for _, c in ipairs(conflicts[t]) do
                        warnings[#warnings + 1] = string.format("[%s] conflicts with %s, which is claimed (%s); skipped",
                            handles[t], c.name, c.value)
                    end
                end
                if ready then
                    order[t] = idx
                    ready_list[#ready_list + 1] = t
                end
            end
        end
    end
    -- "~" sorts after every priority letter; tie-break by file order.
    table.sort(ready_list, function(a, b)
        local pa, pb = a.priority or "~", b.priority or "~"
        if pa ~= pb then return pa < pb end
        return order[a] < order[b]
    end)
    local best = ready_list[1]
    -- A task deferred to the future file never completes where it is, so
    -- an empty queue that waits on one is stalled rather than busy: say so.
    if not best then
        for _, w in ipairs(stalls) do warnings[#warnings + 1] = w end
    end
    return best, handles, warnings, claimed_skipped, ready_list
end

-- The task to start (§5.1): among the unclaimed pending tasks of the active
-- file that match the tag filters, have no unmet dependency, and conflict
-- with no claimed task, the one with the highest priority flag, or the first in file order when none is
-- flagged. A dependency is met only when the task it names is completed,
-- in any task file. opts: file | tasks_dir, tags, not_tags, claim, as, date,
-- all. Returns task (nil when none is ready), handles, warnings, err,
-- claimed_skipped, ready_list.
function M.next(opts)
    opts = opts or {}
    if opts.all and opts.claim then
        return nil, nil, nil, "--all cannot be used with --claim"
    end
    local claimant
    if opts.claim then
        local cerr
        claimant, cerr = resolve_claimant(opts.as)
        if not claimant then return nil, nil, nil, cerr end
    end

    local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
    local file = opts.file or cfg.active_path

    if not opts.claim then
        local lines = read_file(file)
        if not lines then return nil, nil, nil, "no such file: " .. file end
        local best, handles, warnings, claimed_skipped, ready_list = select_next(lines, file, cfg, opts)
        return best, handles, warnings, nil, claimed_skipped, ready_list
    end

    return tmio.with_lock(dir_of(file), function()
        local lines, nl = read_file(file)
        if not lines then return nil, nil, nil, "no such file: " .. file end
        local best, handles, warnings, claimed_skipped, ready_list = select_next(lines, file, cfg, opts)
        if best then
            local value = (opts.date or os.date("%Y-%m-%d")) .. (claimant ~= "" and (" " .. claimant) or "")
            stamp_field(lines, best, "Claimed", value)
            local ok, werr = write_lines(file, lines, nl)
            if not ok then return nil, nil, nil, werr end
        end
        return best, handles, warnings, nil, claimed_skipped, ready_list
    end)
end

-- ── tm check-order ────────────────────────────────────────────────────────

-- Check a task file (or array of lines) for file-order inversions among
-- pending tasks:
--   1. dependency inversion: a pending task appears before a pending task
--      in the same file that it depends on.
--   2. priority inversion: a pending task with a higher priority flag
--      appears after a lower-priority (or unprioritized) pending task
--      that is not a transitive dependency of it.
-- Completed tasks are ignored. Returns findings array, or nil, err.
function M.check_order(file_or_lines, opts)
    opts = opts or {}
    local lines = file_or_lines
    if type(file_or_lines) == "string" then
        lines = read_file(file_or_lines, opts.warned)
        if not lines then return nil, "no such file: " .. file_or_lines end
    end
    local tasks = tmscan.tasks(lines)
    local handles = M.handles(tasks)

    local pending, pos, by_id = {}, {}, {}
    for _, t in ipairs(tasks) do
        if not t.done then
            pending[#pending + 1] = t
            pos[t] = #pending
            local id = tmid.of(t.summary)
            if id and not by_id[id] then by_id[id] = t end
        end
    end

    local direct_deps = {}
    for _, t in ipairs(pending) do
        local list, seen = {}, {}
        for _, dep in ipairs(tmid.depends(lines, t)) do
            local target = by_id[dep]
            if target and target ~= t and not seen[target] then
                seen[target] = true
                list[#list + 1] = target
            end
        end
        direct_deps[t] = list
    end

    local trans_cache = {}
    local function transitive_deps(t)
        if trans_cache[t] then return trans_cache[t] end
        local visited, queue, head = {}, {}, 1
        for _, d in ipairs(direct_deps[t]) do
            if not visited[d] then
                visited[d] = true
                queue[#queue + 1] = d
            end
        end
        while head <= #queue do
            local cur = queue[head]
            head = head + 1
            local cached = trans_cache[cur]
            if cached then
                for d in pairs(cached) do
                    if d ~= t then visited[d] = true end
                end
            else
                for _, d in ipairs(direct_deps[cur]) do
                    if d ~= t and not visited[d] then
                        visited[d] = true
                        queue[#queue + 1] = d
                    end
                end
            end
        end
        trans_cache[t] = visited
        return visited
    end

    local findings = {}

    -- Dependency inversions
    for _, t in ipairs(pending) do
        for _, d in ipairs(direct_deps[t]) do
            if pos[t] < pos[d] then
                findings[#findings + 1] = {
                    kind = "dependency",
                    handle = handles[t],
                    line = t.line,
                    other_handle = handles[d],
                    other_line = d.line,
                    message = string.format("[%s] (line %d) depends on [%s] (line %d), which appears below it",
                        handles[t], t.line, handles[d], d.line),
                }
            end
        end
    end

    -- Priority inversions
    for j = 2, #pending do
        local later = pending[j]
        if later.priority then
            local deps_set
            for i = 1, j - 1 do
                local earlier = pending[i]
                local pe = earlier.priority or "~"
                if later.priority < pe then
                    if not deps_set then deps_set = transitive_deps(later) end
                    if not deps_set[earlier] then
                        local pe_label = earlier.priority and ("(" .. earlier.priority .. ")") or "unprioritized"
                        findings[#findings + 1] = {
                            kind = "priority",
                            handle = handles[later],
                            line = later.line,
                            other_handle = handles[earlier],
                            other_line = earlier.line,
                            message = string.format("[%s] ((%s), line %d) appears after lower-priority [%s] (%s, line %d)",
                                handles[later], later.priority, later.line, handles[earlier], pe_label, earlier.line),
                        }
                    end
                end
            end
        end
    end

    return findings
end

-- ── tm reorder ────────────────────────────────────────────────────────────

local function format_val_errors(file, errors)
    local msgs = {}
    for _, e in ipairs(errors) do
        msgs[#msgs + 1] = string.format("  %s:%d: [%s] %s", file, e.line, e.rule, e.msg)
    end
    return table.concat(msgs, "\n")
end

-- Atomically reorder or batch-move multiple tasks under .tm.lock.
-- opts: queries (ordered list), from, to (both default to active.tm.md),
-- section | before | after, tasks_dir.
-- Refuses empty list, unknown/ambiguous/duplicate handles, anchor self-move,
-- or if the resulting file(s) fail validation.
-- Returns true, count, { from=, to=, same= }; or false, reason, detail.
function M.reorder(opts)
    opts = opts or {}
    local queries = opts.queries or {}
    if #queries == 0 then
        return false, "no task handles given"
    end
    if opts.before and opts.after then
        return false, "give --before or --after, not both"
    end
    if (opts.before or opts.after) and opts.section then
        return false, "--before/--after place the tasks exactly; drop --section"
    end

    local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
    local from = opts.from or cfg.active_path
    local to = opts.to or cfg.active_path
    local anchor = opts.before or opts.after
    local warned = {}

    local function trim_leading_blanks(lines)
        local first = 1
        while first <= #lines and lines[first]:match("^%s*$") do
            first = first + 1
        end
        if first == 1 then return lines end
        local out = {}
        for i = first, #lines do out[#out + 1] = lines[i] end
        return out
    end

    local function default_reorder_at(orig_lines)
        local first_nb
        for i = 1, #orig_lines do
            if not orig_lines[i]:match("^%s*$") then first_nb = i break end
        end
        if not first_nb then return 1 end
        local first_kind = tmscan.classify(orig_lines[first_nb])
        if first_kind ~= "heading" then
            if first_kind == "task" then return 1 end
            local last_pre = first_nb
            for i = first_nb + 1, #orig_lines do
                local kind = tmscan.classify(orig_lines[i])
                if kind == "task" or kind == "heading" then break end
                if kind ~= "blank" then last_pre = i end
            end
            return last_pre + 1
        end
        local hs = headings(orig_lines)
        if #hs == 0 then return 1 end
        local h_idx = 1
        if hs[1].level == 1 and #hs >= 2 and hs[2].level > 1 then
            local only_blanks = true
            for i = hs[1].line + 1, hs[2].line - 1 do
                if not orig_lines[i]:match("^%s*$") then only_blanks = false break end
            end
            if only_blanks then h_idx = 2 end
        end
        local stop = hs[h_idx + 1] and (hs[h_idx + 1].line - 1) or #orig_lines
        local last_pre = hs[h_idx].line
        for i = hs[h_idx].line + 1, stop do
            local kind = tmscan.classify(orig_lines[i])
            if kind == "task" or kind == "heading" then break end
            if kind ~= "blank" then last_pre = i end
        end
        return last_pre + 1
    end

    return with_locks({ dir_of(from), dir_of(to) }, function()
        local src, src_nl = read_file(from, warned)
        if not src then return false, "no such file: " .. from end
        local same = same_file(from, to)
        local dest, dest_nl
        if same then
            dest, dest_nl = src, src_nl
        else
            dest, dest_nl = read_file(to, warned)
            if not dest then return false, "no such file: " .. to end
        end

        local src_tasks = tmscan.tasks(src)
        local src_handles = M.handles(src_tasks)
        local selected, seen_tasks = {}, {}
        for _, q in ipairs(queries) do
            local task, err, candidates = M.find_task(src_tasks, q)
            if not task then
                return false, err, { candidates = candidates, handles = src_handles,
                    query = q, searched = { from } }
            end
            if seen_tasks[task] then
                return false, string.format("duplicate handle '%s' (task [%s] listed more than once)",
                    q, src_handles[task] or task.hash:sub(1, M.MIN_HANDLE))
            end
            seen_tasks[task] = true
            selected[#selected + 1] = task
        end

        if same and anchor then
            local anchor_task, aerr, acands = M.find_task(src_tasks, anchor)
            if not anchor_task then
                return false, aerr, { candidates = acands, handles = src_handles,
                    query = anchor, searched = { to } }
            end
            if seen_tasks[anchor_task] then
                return false, "cannot place tasks relative to a task being moved"
            end
        end

        local combined_block = {}
        local drop = {}
        for idx, t in ipairs(selected) do
            if idx > 1 then combined_block[#combined_block + 1] = "" end
            local last = block_end(src, t)
            for line_no = t.line, last do
                combined_block[#combined_block + 1] = src[line_no]
                drop[line_no] = true
            end
        end

        local rest = {}
        for line_no = 1, #src do
            if not drop[line_no] then rest[#rest + 1] = src[line_no] end
        end
        local src_started_blank = src[1] ~= nil and src[1]:match("^%s*$") ~= nil
        if not src_started_blank then
            rest = trim_leading_blanks(rest)
        end

        local target = same and rest or dest
        local at, aerr, adetail
        if anchor or opts.section then
            at, aerr, adetail = placement(target, opts)
            if not at then
                if adetail then adetail.searched = adetail.searched or { to } end
                return false, adetail and aerr or (aerr .. " in " .. to), adetail
            end
        else
            at = default_reorder_at(same and src or dest)
        end

        local new_to = tmsweep_core.normalize_blank_lines(splice(target, at, combined_block))
        local to_errs = tmval.validate_lines(new_to)
        if #to_errs > 0 then
            return false, "resulting file would fail validation; nothing written:\n" .. format_val_errors(to, to_errs)
        end

        if not same then
            local new_from = tmsweep_core.normalize_blank_lines(rest)
            local from_errs = tmval.validate_lines(new_from)
            if #from_errs > 0 then
                return false, "resulting file would fail validation; nothing written:\n" .. format_val_errors(from, from_errs)
            end
            local ok, werr = write_lines(to, new_to, dest_nl)
            if not ok then return false, werr end
            ok, werr = write_lines(from, new_from, src_nl)
            if not ok then return false, werr end
        else
            local ok, werr = write_lines(to, new_to, dest_nl)
            if not ok then return false, werr end
        end

        return true, #selected, { from = from, to = to, same = same }
    end)
end

-- ── CLI ───────────────────────────────────────────────────────────────────

local USAGE = {
    list = "Usage: tm list [--pending|--all] [--claimed|--unclaimed] [--not TAG]... [TAG...] [--tasks-dir DIR] [file...]   (TAG: +project or @context)",
    tree = "Usage: tm tree [--pending|--all] [--ascii] [--why ID] [--not TAG]... [TAG...] [--tasks-dir DIR] [file...]   (TAG: +project or @context)",
    next = "Usage: tm next [--all | --claim [--as NAME]] [--not TAG]... [TAG...] [--file FILE] [--tasks-dir DIR]   (TAG: +project or @context)",
    id   = "Usage: tm id [--tasks-dir DIR] [file...]",
    tag  = "Usage: tm tag [options] [--] <handle> [+TAG|@TAG]... [--remove TAG]...   (options: --file FILE, --tasks-dir DIR)\n" ..
           "  Add or remove +project/@context tags on the task's own line under the directory lock.",
    done = "Usage: tm done [options] [--] <handle-or-pattern>   (options: --git [REV], --file FILE, --tasks-dir DIR)",
    claim = "Usage: tm claim [options] [--] <handle-or-pattern>   (options: --as NAME, --force, --file FILE, --tasks-dir DIR)",
    release = "Usage: tm release [options] [--] <handle-or-pattern>   (options: --as NAME, --force, --file FILE, --tasks-dir DIR)",
    move = "Usage: tm move [options] [--] <handle-or-pattern>   (options: --from FILE, --to FILE, --section SECTION | --before TASK | --after TASK, --tasks-dir DIR)",
    reorder = "Usage: tm reorder [--from FILE] [--to FILE] [--section SECTION | --before TASK | --after TASK] [--tasks-dir DIR] [--stdin | <handle>...]\n" ..
           "  Atomically reorders or batch-moves multiple tasks in the given order under .tm.lock.",
    ["check-order"] = "Usage: tm check-order [--tasks-dir DIR] [file...]\n" ..
           "  Flags pending task file-order inversions against Depends: and priority flags.",
    payload = "Usage: tm payload [options] [--] <handle-or-pattern>   (options: --append | --replace, --file FILE, --tasks-dir DIR)\n" ..
           "  Prints the task's payload without its four-space indent. --append adds standard input beneath it,\n" ..
           "  --replace puts standard input in its place; the input is unindented payload content.",
    search = "Usage: tm search [--all] [--not TAG]... [TAG...] [--tasks-dir DIR] [--] <text> [file...]\n" ..
           "  Lists tasks whose line or payload contains <text> (literal, case-insensitive): active and future\n" ..
           "  files by default, --all adds completed tasks and the archive. Exit 1 when nothing matches.",
    add  = "Usage: tm add [options] [--] <task-text>   (options: -p|--priority PRI, --section SECTION | --before TASK | --after TASK, --file FILE, --tasks-dir DIR)\n" ..
           "  A new identifier is stamped unless <task-text> already carries one (e.g. id:z0114), which must be unused.",
}

local VALUE_OPTS = {
    ["--tasks-dir"] = "tasks_dir", ["--file"] = "file", ["--section"] = "section",
    ["-p"] = "priority", ["--priority"] = "priority", ["--from"] = "from", ["--to"] = "to",
    ["--before"] = "before", ["--after"] = "after", ["--as"] = "as",
}

-- Short SHA of a commit-ish, verified to exist; nil if it does not resolve.
local function resolve_git_sha(rev)
    local p = io.popen("git rev-parse --verify --quiet --short " ..
        tmio.shell_quote((rev or "HEAD") .. "^{commit}") .. " 2>/dev/null")
    local out = p and p:read("*l")
    if p then p:close() end
    if out and out:match("^%x%x%x%x%x%x%x+$") then return out end
    return nil
end

local function handle_of(task, handles)
    return handles and handles[task] or task.hash:sub(1, M.MIN_HANDLE)
end

-- Turn a failed lookup/mutation into a message and exit.
local function report_failure(query, reason, detail)
    detail = detail or {}
    query = detail.query or query
    if reason == "ambiguous_hash" or reason == "ambiguous_pattern" then
        tmio.die(string.format("Ambiguous %s '%s' matches %d tasks:\n%s\n%s",
            reason == "ambiguous_hash" and "handle" or "pattern", query, #detail.candidates,
            M.format_candidates(detail.candidates, detail.handles),
            "Use one of the handles shown, or a more specific pattern."))
    elseif reason == "already_completed" then
        tmio.die(string.format("Task is already completed: [%s] %s",
            handle_of(detail.task, detail.handles), detail.task.summary))
    elseif reason == "already_claimed" then
        tmio.die(string.format("Task is already claimed (%s): [%s] %s",
            detail.value or "", handle_of(detail.task, detail.handles), detail.task.summary))
    elseif reason == "conflicts" then
        local holders = {}
        for _, c in ipairs(detail.conflicts) do
            holders[#holders + 1] = string.format("%s (claimed: %s)", c.name, c.value)
        end
        tmio.die(string.format("Task conflicts with %s: [%s] %s\nWait for it to be completed or released, or claim anyway with --force.",
            table.concat(holders, ", "), handle_of(detail.task, detail.handles), detail.task.summary))
    elseif reason == "not_claimed" then
        tmio.die(string.format("Task is not claimed: [%s] %s",
            handle_of(detail.task, detail.handles), detail.task.summary))
    elseif reason == "not_found" then
        if detail.searched then
            tmio.die(string.format("No task found matching '%s' in %s.%s", query,
                table.concat(detail.searched, ", "), detail.inferred and " Use --from FILE to search elsewhere." or ""))
        end
        tmio.die(string.format("No task found matching '%s'.", query))
    end
    tmio.die(tostring(reason))
end

function M.run(subcmd, args)
    args = args or {}
    local opts, positionals = {}, {}
    local filter = "pending"
    local filter_opt = nil
    local not_tags = {}
    local remove_tags = {}
    local git_flag, git_rev, git_at = false, nil, nil
    local use_stdin = false

    local i = 1
    while i <= #args do
        local a = args[i]
        if a == "--" then
            -- End of options: everything after is task text or a pattern,
            -- even when it starts with '-'.
            for j = i + 1, #args do positionals[#positionals + 1] = args[j] end
            break
        elseif a == "--not" then
            if not args[i + 1] then tmio.die(a .. " requires an argument") end
            not_tags[#not_tags + 1] = args[i + 1]
            i = i + 1
        elseif a == "--remove" then
            if subcmd ~= "tag" then tmio.die("--remove applies only to tm tag\n" .. USAGE[subcmd]) end
            if not args[i + 1] then tmio.die("--remove requires an argument\n" .. USAGE.tag) end
            remove_tags[#remove_tags + 1] = args[i + 1]
            i = i + 1
        elseif VALUE_OPTS[a] then
            if not args[i + 1] then tmio.die(a .. " requires an argument") end
            opts[VALUE_OPTS[a]] = args[i + 1]
            i = i + 1
        elseif a == "--pending" then
            filter = "pending"
            filter_opt = a
        elseif a == "--all" then
            filter = "all"
            filter_opt = a
        elseif a == "--claimed" or a == "--unclaimed" then
            if subcmd ~= "list" then tmio.die(a .. " applies only to tm list\n" .. USAGE[subcmd]) end
            if opts.claim_filter then tmio.die("give --claimed or --unclaimed, not both\n" .. USAGE.list) end
            opts.claim_filter = a:sub(3)
        elseif a == "--ascii" then
            if subcmd ~= "tree" then tmio.die("--ascii applies only to tm tree\n" .. USAGE[subcmd]) end
            opts.ascii = true
        elseif a == "--why" then
            if subcmd ~= "tree" then tmio.die("--why applies only to tm tree\n" .. USAGE[subcmd]) end
            i = i + 1
            if not args[i] then tmio.die("--why requires an argument\n" .. USAGE.tree) end
            opts.why = args[i]
        elseif a:match("^%-%-why=") then
            if subcmd ~= "tree" then tmio.die("--why applies only to tm tree\n" .. USAGE[subcmd]) end
            opts.why = a:sub(7)
        elseif a == "--append" or a == "--replace" then
            if subcmd ~= "payload" then tmio.die(a .. " applies only to tm payload\n" .. USAGE[subcmd]) end
            if opts.mode then tmio.die("give --append or --replace, not both\n" .. USAGE.payload) end
            opts.mode = a:sub(3)
        elseif a == "--force" then
            if subcmd ~= "claim" and subcmd ~= "release" then tmio.die("--force applies only to tm claim and tm release\n" .. USAGE[subcmd]) end
            opts.force = true
        elseif a == "--claim" then
            if subcmd ~= "next" then tmio.die("--claim applies only to tm next\n" .. USAGE[subcmd]) end
            opts.claim = true
        elseif a == "--stdin" then
            if subcmd ~= "reorder" then tmio.die("--stdin applies only to tm reorder\n" .. USAGE[subcmd]) end
            use_stdin = true
        elseif a == "--git" then
            git_flag, git_at = true, #positionals + 1
        elseif a:match("^%-%-git=") then
            git_flag, git_rev = true, a:sub(7)
        elseif a == "-h" or a == "--help" then
            print(USAGE[subcmd])
            os.exit(0)
        elseif a:match("^%-") then
            tmio.die("Unknown option: " .. a .. "\n" .. USAGE[subcmd])
        else
            positionals[#positionals + 1] = a
        end
        i = i + 1
    end

    -- `--git` takes an optional REV: the word right after it is the REV
    -- exactly when the command would otherwise have one positional too many
    -- (`tm done --git abc1234 Fix` and `tm done Fix --git abc1234` both
    -- name a rev; `tm done --git Fix` and `tm done Fix --git` use HEAD).
    if git_flag and git_at and subcmd == "done" and #positionals >= 2 and positionals[git_at] then
        git_rev = table.remove(positionals, git_at)
    end
    if git_flag and subcmd ~= "done" then
        tmio.die("--git applies only to tm done\n" .. USAGE[subcmd])
    end
    if opts.as ~= nil and subcmd ~= "claim" and subcmd ~= "next" and subcmd ~= "release" then
        tmio.die("--as applies only to tm claim, tm next, and tm release\n" .. USAGE[subcmd])
    end
    if opts.as ~= nil and subcmd == "next" and not opts.claim then
        tmio.die("--as requires --claim with tm next\n" .. USAGE.next)
    end

    -- For list, tree, and next, a positional starting with '+' or '@' is a tag
    -- filter; anything else names a file (`./@name` for a file so named).
    local tags = {}
    if subcmd == "list" or subcmd == "tree" or subcmd == "next" or subcmd == "search" then
        local others = {}
        for _, p in ipairs(positionals) do
            if p:match("^[+@]") then tags[#tags + 1] = p else others[#others + 1] = p end
        end
        positionals = others
    elseif #not_tags > 0 then
        tmio.die("--not applies only to tm list, tm tree, tm next, and tm search\n" .. USAGE[subcmd])
    end

    if subcmd == "next" then
        if #positionals > 0 then
            tmio.die("Unexpected argument: " .. positionals[1] .. " (a tag starts with + or @)\n" .. USAGE.next)
        end
        if filter == "all" and opts.claim then
            tmio.die("--all cannot be used with --claim\n" .. USAGE.next)
        end
        local task, handles, warnings, err, claimed_skipped, ready_list = M.next({
            file = opts.file, tasks_dir = opts.tasks_dir, tags = tags, not_tags = not_tags,
            claim = opts.claim, as = opts.as, all = (filter == "all"),
        })
        if err then tmio.die(err) end
        for _, w in ipairs(warnings) do io.stderr:write("tm: " .. w .. "\n") end
        if filter == "all" and ready_list and #ready_list > 0 then
            for _, t in ipairs(ready_list) do
                print(string.format("[%s] %s", handles[t], t.summary))
            end
        elseif task then
            print(string.format("[%s] %s", handles[task], task.summary))
            if not opts.claim then
                -- On stderr, so a script reading stdout sees only the task.
                io.stderr:write(string.format("tm: claim it before starting: tm claim %s (or tm next --claim)\n",
                    tmid.of(task.summary) and (tmid.PREFIX .. tmid.of(task.summary)) or handles[task]))
            end
        elseif claimed_skipped and claimed_skipped > 0 then
            io.stderr:write(string.format("tm: no task is ready (%d claimed; see tm list)\n", claimed_skipped))
        else
            io.stderr:write("tm: no task is ready\n")
        end
        os.exit(0)
    end

    if subcmd == "search" then
        if #positionals == 0 then tmio.die("tm search requires text to look for.\n" .. USAGE.search) end
        local text = table.remove(positionals, 1)
        local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
        local files = positionals
        if #files == 0 then
            if filter == "all" then
                files = tmid.task_files(cfg)
            else
                for _, p in ipairs({ cfg.active_path, cfg.future_path }) do
                    if tmio.file_exists(p) then files[#files + 1] = p end
                end
            end
        end
        local out, err = M.search(files, text, { filter = filter, tags = tags, not_tags = not_tags, warned = {} })
        if not out then tmio.die(err) end
        for _, line in ipairs(out) do print(line) end
        if #out == 0 then
            io.stderr:write("tm: no task matches '" .. text .. "'\n")
            os.exit(1)
        end
        os.exit(0)
    end

    if subcmd == "id" then
        local ok, stamped, duplicates = M.stamp({
            tasks_dir = opts.tasks_dir, files = #positionals > 0 and positionals or nil,
        })
        if not ok then tmio.die("Failed to stamp identifiers: " .. tostring(stamped)) end
        for _, s in ipairs(stamped) do
            print(string.format("Stamped: [%s] %s", s.id, s.summary))
        end
        if #stamped == 0 then print("Nothing to stamp: every pending task has an identifier.") end
        for _, d in ipairs(duplicates) do
            io.stderr:write("tm: " .. tmid.describe_duplicate(d) .. "\n")
        end
        os.exit(0)
    end

    if subcmd == "check-order" then
        if opts.file then tmio.die("--file does not apply to tm check-order; pass file paths positionally\n" .. USAGE["check-order"]) end
        if filter_opt then tmio.die(filter_opt .. " does not apply to tm check-order\n" .. USAGE["check-order"]) end
        if opts.section then tmio.die("--section does not apply to tm check-order\n" .. USAGE["check-order"]) end
        if opts.before then tmio.die("--before does not apply to tm check-order\n" .. USAGE["check-order"]) end
        if opts.after then tmio.die("--after does not apply to tm check-order\n" .. USAGE["check-order"]) end
        if opts.from then tmio.die("--from does not apply to tm check-order\n" .. USAGE["check-order"]) end
        if opts.to then tmio.die("--to does not apply to tm check-order\n" .. USAGE["check-order"]) end
        if opts.priority then tmio.die("-p/--priority does not apply to tm check-order\n" .. USAGE["check-order"]) end
        local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
        local files = #positionals > 0 and positionals or { cfg.active_path }
        local warned = #files > 1 and {} or nil
        local total, dep_count, pri_count = 0, 0, 0
        for idx, f in ipairs(files) do
            local findings, err = M.check_order(f, { warned = warned })
            if not findings then tmio.die(err) end
            if #files > 1 and #findings > 0 then
                if total > 0 then print("") end
                print("== " .. f)
            end
            for _, item in ipairs(findings) do
                print(item.message)
                total = total + 1
                if item.kind == "dependency" then dep_count = dep_count + 1
                else pri_count = pri_count + 1 end
            end
        end
        if total == 0 then
            if #files > 1 then
                print(string.format("0 inversions found across %d files.", #files))
            else
                print("0 inversions found.")
            end
            os.exit(0)
        end
        print(string.format("%d %s found (%d dependency, %d priority).",
            total, total == 1 and "inversion" or "inversions", dep_count, pri_count))
        os.exit(1)
    end

    if subcmd == "reorder" then
        if opts.file then tmio.die("--file does not apply to tm reorder; use --from FILE --to FILE\n" .. USAGE.reorder) end
        if filter_opt then tmio.die(filter_opt .. " does not apply to tm reorder\n" .. USAGE.reorder) end
        if opts.priority then tmio.die("-p/--priority does not apply to tm reorder\n" .. USAGE.reorder) end
        if use_stdin and #positionals > 0 then
            tmio.die("give handles via --stdin or as arguments, not both\n" .. USAGE.reorder)
        end
        local queries = positionals
        if use_stdin then
            queries = {}
            local raw = io.stdin:read("*a") or ""
            for _, line in ipairs(tmscan.lines_of(raw)) do
                local trimmed = line:match("^%s*(.-)%s*$")
                if trimmed ~= "" then queries[#queries + 1] = trimmed end
            end
        end
        if #queries == 0 then
            tmio.die("tm reorder requires at least one task handle.\n" .. USAGE.reorder)
        end
        local ok, res, detail = M.reorder({
            queries = queries, from = opts.from, to = opts.to,
            section = opts.section, before = opts.before, after = opts.after,
            tasks_dir = opts.tasks_dir,
        })
        if not ok then report_failure(nil, res, detail) end
        local count = res
        local label = count == 1 and "task" or "tasks"
        if detail.same then
            print(string.format("Reordered %d %s in %s.", count, label, detail.to:match("[^/]*$")))
        else
            print(string.format("Moved %d %s from %s to %s.", count, label,
                detail.from:match("[^/]*$"), detail.to:match("[^/]*$")))
        end
        os.exit(0)
    end

    if subcmd == "list" or subcmd == "tree" then
        local cfg = tmconfig.resolve({ tasks_dir = opts.tasks_dir })
        local files = #positionals > 0 and positionals or { cfg.active_path }
        local warned = #files > 1 and {} or nil
        local dep_locations
        if subcmd == "tree" then
            local all = tmid.task_files(cfg)
            for _, f in ipairs(files) do with_file(all, f) end
            dep_locations = tmid.locations(all)
        end
        if subcmd == "tree" and opts.why then
            local out, last_err
            local search = {}
            for _, f in ipairs(files) do with_file(search, f) end
            for _, f in ipairs(tmid.task_files(cfg)) do with_file(search, f) end
            for _, f in ipairs(search) do
                local lines_out, err = M.format_why(f, opts.why, { cfg = cfg, dep_locations = dep_locations })
                if lines_out then
                    out = lines_out
                    break
                else
                    last_err = err
                end
            end
            if not out then tmio.die("tm tree: " .. (last_err or ("no task matching '" .. opts.why .. "'"))) end
            for _, line in ipairs(out) do print(line) end
            os.exit(0)
        end
        for idx, f in ipairs(files) do
            local items, err
            if subcmd == "tree" then
                items, err = M.format_tree(f, {
                    filter = filter, ascii = opts.ascii,
                    tags = tags, not_tags = not_tags, warned = warned,
                    cfg = cfg, dep_locations = dep_locations,
                })
            else
                items, err = M.format_list(f, {
                    filter = filter, claim_filter = opts.claim_filter,
                    tags = tags, not_tags = not_tags, warned = warned,
                })
            end
            if not items then tmio.die(err) end
            if #files > 1 then
                if idx > 1 then print("") end
                print("== " .. f)
            end
            for _, item in ipairs(items) do print(item) end
            if #items == 0 then
                -- On stderr, so a script reading stdout still sees an
                -- empty listing.
                io.stderr:write(string.format("tm: no %stasks in %s\n",
                    filter == "all" and "" or "pending ", f))
            end
        end
        os.exit(0)
    end

    if subcmd == "tag" then
        if #positionals == 0 then tmio.die("tm tag requires a task handle or pattern.\n" .. USAGE.tag) end
        local query = table.remove(positionals, 1)
        local add_tags = positionals
        if #add_tags == 0 and #remove_tags == 0 then
            tmio.die("tm tag requires at least one tag to add or --remove TAG.\n" .. USAGE.tag)
        end
        local ok, res, detail, new_line, changed, notes = M.tag({
            query = query, file = opts.file, tasks_dir = opts.tasks_dir,
            add = add_tags, remove = remove_tags,
        })
        if not ok then report_failure(query, res, detail) end
        for _, n in ipairs(notes or {}) do io.stderr:write("tm: " .. n .. "\n") end
        print(new_line)
        if not changed then
            io.stderr:write("tm: unchanged\n")
        end
        os.exit(0)
    end

    if subcmd == "add" then
        if #positionals == 0 then tmio.die("tm add requires task text.\n" .. USAGE.add) end
        local ok, res, handles = M.add({
            text = table.concat(positionals, " "), priority = opts.priority,
            section = opts.section, file = opts.file, tasks_dir = opts.tasks_dir,
            before = opts.before, after = opts.after,
        })
        if not ok then
            if handles and handles.query then report_failure(nil, res, handles) end
            tmio.die("Failed to add task: " .. tostring(res))
        end
        print(string.format("Added: [%s] %s", handle_of(res, handles), res.summary))
        os.exit(0)
    end

    if #positionals == 0 then
        tmio.die("tm " .. subcmd .. " requires a task handle or pattern.\n" .. USAGE[subcmd])
    elseif #positionals > 1 then
        tmio.die("Unexpected argument: " .. positionals[2] ..
            " (quote a multi-word pattern)\n" .. USAGE[subcmd])
    end
    local query = positionals[1]

    if subcmd == "done" then
        local git_sha
        if git_flag then
            git_sha = resolve_git_sha(git_rev)
            if not git_sha then tmio.die("Not a commit in this repository: " .. (git_rev or "HEAD")) end
        end
        local ok, res, detail = M.done({
            file = opts.file, tasks_dir = opts.tasks_dir, query = query, git_sha = git_sha,
        })
        if not ok then report_failure(query, res, detail) end
        print(string.format("Completed: [%s] %s", handle_of(res, detail), res.summary))
        os.exit(0)
    end

    if subcmd == "claim" then
        local ok, res, detail = M.claim({
            file = opts.file, tasks_dir = opts.tasks_dir, query = query, as = opts.as, force = opts.force,
        })
        if not ok then report_failure(query, res, detail) end
        print(string.format("Claimed: [%s] %s", handle_of(res, detail), res.summary))
        os.exit(0)
    end

    if subcmd == "release" then
        local ok, res, detail = M.release({
            file = opts.file, tasks_dir = opts.tasks_dir, query = query, as = opts.as, force = opts.force,
        })
        if not ok then report_failure(query, res, detail) end
        print(string.format("Released: [%s] %s", handle_of(res, detail), res.summary))
        os.exit(0)
    end

    if subcmd == "payload" then
        local ok, res, detail, payload = M.payload({
            query = query, file = opts.file, tasks_dir = opts.tasks_dir, mode = opts.mode,
            text = opts.mode and io.read("*a") or nil,
        })
        if not ok then report_failure(query, res, detail) end
        if opts.mode then
            print(string.format("%s: [%s] %s", opts.mode == "append" and "Appended" or "Replaced",
                handle_of(res, detail), res.summary))
        elseif #payload > 0 then
            io.write(table.concat(payload, "\n"), "\n")
        end
        os.exit(0)
    end

    if subcmd == "move" then
        local ok, res, detail, info = M.move({
            query = query, from = opts.from or opts.file, to = opts.to,
            section = opts.section, tasks_dir = opts.tasks_dir,
            before = opts.before, after = opts.after,
        })
        if not ok then report_failure(query, res, detail) end
        local from_note = info and not info.same and (" (from " .. info.from:match("[^/]*$") .. ")") or ""
        print(string.format("Moved: [%s] %s%s", handle_of(res, detail), res.summary, from_note))
        os.exit(0)
    end
end

return M
