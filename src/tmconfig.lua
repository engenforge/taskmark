#!/usr/bin/env lua
-- tmconfig — SPEC-TASKMARK-07 §9 configuration resolution.
--
-- Resolves the on-disk paths tm's subcommands operate on (the .tasks/
-- directory itself, active.tm.md/future.tm.md/completed.tm.md, the archive/
-- subdirectory name) from, per key, in order of
-- precedence:
--   1. Explicit values passed by the caller (typically parsed CLI flags,
--      e.g. --tasks-dir)
--   2. An optional `.taskmarkrc` file in the current working directory
--   3. An optional global `$XDG_CONFIG_HOME/taskmark/config` file (falling
--      back to `~/.config/taskmark/config` when XDG_CONFIG_HOME is unset or
--      empty)
--   4. Built-in conventional defaults
--
-- A missing, unreadable, or malformed config file is never an error --
-- resolution silently falls through to the next layer, so a project with no
-- config file behaves exactly as documented before configuration existed.
-- Both files are parsed with tmmeta's relaxed flat `key: value` reader
-- (§9.1); no serialization dependency of any kind.

local function self_dir()
    local s = (debug.getinfo and debug.getinfo(1, "S").source:match("^@(.*)$")) or (arg and arg[0]) or "."
    return s:match("^(.*)/[^/]+$") or "."
end

do
    local dir = self_dir()
    package.path = dir .. "/?.lua;" .. dir .. "/../share/tm/?.lua;" .. package.path
end

local tmmeta = require("tmmeta")
local tmio   = require("tmio")

local M = {}

-- Conventional defaults unchanged when no configuration is present.
M.DEFAULTS = {
    tasks_dir         = ".tasks",
    active_file       = "active.tm.md",
    future_file       = "future.tm.md",
    completed_file    = "completed.tm.md",
    archive_dir       = "archive",
    archive_max_bytes = "0",
}

M.CONFIG_FILENAME = ".taskmarkrc"

-- The pre-0.4 default task directory. Used only when tasks_dir is not
-- configured anywhere, the default directory does not exist, and this one
-- does -- so an existing project keeps working after upgrading.
M.LEGACY_TASKS_DIR = "doc/tasks"

-- The global config file path: overrides.global_config_path, if given,
-- names an alternate file to load instead (mainly for tests).
function M.global_config_path()
    local xdg = os.getenv("XDG_CONFIG_HOME")
    if xdg and xdg ~= "" then
        return xdg .. "/taskmark/config"
    end
    local home = os.getenv("HOME") or ""
    return home .. "/.config/taskmark/config"
end

-- Read a file's lines (without trailing newlines) into an array, or nil if
-- the file does not exist / cannot be opened.
local function read_lines(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local lines = {}
    for line in f:lines() do
        lines[#lines + 1] = line
    end
    f:close()
    return lines
end

-- Every key of a config file; {} if the file is absent, empty, or contains a
-- line the reader rejects -- config loading never fails the caller.
local function parse_file(path)
    local lines = read_lines(path)
    if not lines then return {} end
    local ok, parsed = pcall(tmmeta.parse_lines, lines, { relaxed = true })
    return ok and parsed or {}
end

-- The value of a key that only the global config file may set, such as
-- `workspace`: a project's .taskmarkrc must not name paths outside it.
function M.global_value(key)
    local v = parse_file(M.global_config_path())[key]
    return v ~= "" and v or nil
end

-- Read and parse a config file (default: M.CONFIG_FILENAME in the current
-- directory). Returns a table holding only the recognized string keys it
-- found.
function M.load(path)
    local parsed = parse_file(path or M.CONFIG_FILENAME)
    local out = {}
    for key in pairs(M.DEFAULTS) do
        local v = parsed[key]
        if type(v) == "string" and v ~= "" then
            out[key] = v
        end
    end
    return out
end

-- The main checkout enclosing `dir`, when `dir` is the root of a linked
-- worktree mounted inside its own repository (.git file pointing to an
-- ancestor's .git/worktrees/); nil otherwise.
local function enclosing_main_checkout(dir)
    local f = io.open(dir .. "/.git", "r")
    local line = f and f:read("*l") or ""
    if f then f:close() end
    local target = line:match("^gitdir:%s*(.-)%s*$")
    if not target then return nil end
    if not target:match("^/") then
        target = tmio.realpath(dir .. "/" .. target) or (dir .. "/" .. target)
    end
    local main_repo = target:match("^(.-)/%.git/worktrees/")
    if not main_repo then return nil end
    main_repo = tmio.realpath(main_repo) or main_repo
    if dir:sub(1, #main_repo + 1) == main_repo .. "/" then return main_repo end
    return nil
end

-- Whether `dir` is the root of a Git repository or worktree that acts as
-- a project boundary (stopping upward config discovery).
-- A standalone repository (.git directory), a submodule (.git file pointing
-- to modules/), or a worktree whose main checkout is NOT an ancestor of `dir`
-- are boundaries. A linked worktree mounted inside its own enclosing repository
-- is not a boundary: the upward search continues into the enclosing
-- repository holding .taskmarkrc.
local function is_git_boundary(dir)
    local git_dir = dir .. "/.git"
    if tmio.dir_exists(git_dir) then return true end
    return tmio.file_exists(git_dir) and enclosing_main_checkout(dir) == nil
end

-- The main checkout a search upward from `dir` passes into: that of the
-- nearest linked worktree nested in its own repository, at or above `dir`.
-- nil when a project boundary or the filesystem root comes first.
local function main_checkout_above(dir)
    local cur = dir
    while cur and cur ~= "" and cur ~= "/" do
        local main = enclosing_main_checkout(cur)
        if main then return main end
        if is_git_boundary(cur) then return nil end
        cur = cur:match("^(.*)/[^/]+$")
    end
    return nil
end

-- Search upward from `start_dir` (default: ".") for `.taskmarkrc`, stopping
-- at the enclosing Git worktree or repository root (where .git exists as a
-- directory or file), or at the filesystem root. Returns:
--   config_path, root_dir
-- where config_path is the path to .taskmarkrc, and root_dir is the directory
-- containing it. If no .taskmarkrc is found, config_path is nil and root_dir
-- is the repository root (if stopped by a .git boundary) or nil.
function M.find_config(start_dir)
    local cur = tmio.realpath(start_dir or ".")
    if not cur then return nil, nil end

    while true do
        local cand = cur .. "/" .. M.CONFIG_FILENAME
        if tmio.file_exists(cand) then
            return cand, cur
        end
        if is_git_boundary(cur) then
            return nil, cur
        end
        if cur == "/" then
            return nil, nil
        end
        local parent = cur:match("^(.*)/[^/]+$")
        if not parent or parent == "" then parent = "/" end
        cur = parent
    end
end

-- Merge explicit `overrides` (e.g. a parsed --tasks-dir; nil fields are
-- skipped) over the local .taskmarkrc over the global config file over the
-- built-in defaults, per key -- not per file -- then derive the file paths
-- tools actually open.
--
-- overrides.config_path, if given, names an alternate local config file to
-- load instead of M.CONFIG_FILENAME; overrides.global_config_path, if
-- given, names an alternate global config file to load instead of
-- M.global_config_path() (both mainly for tests).
function M.resolve(overrides)
    overrides = overrides or {}
    local config_file, root_dir
    if overrides.config_path then
        config_file = overrides.config_path
    else
        config_file, root_dir = M.find_config(overrides.start_dir)
    end

    local local_cfg = config_file and M.load(config_file) or {}
    local global_cfg = M.load(overrides.global_config_path or M.global_config_path())

    local cfg = {}
    for key, default in pairs(M.DEFAULTS) do
        cfg[key] = overrides[key] or local_cfg[key] or global_cfg[key] or default
    end

    -- A relative tasks_dir is looked up in the directory holding
    -- .taskmarkrc (or the repository root, or the current directory); when
    -- it is missing there and that directory lies in a linked worktree
    -- nested in its own repository, in the enclosing main checkout: an
    -- orphan-branch task directory is mounted only there, while every
    -- worktree checks out its own copy of a committed .taskmarkrc. An
    -- unconfigured tasks_dir also tries the legacy directory in each.
    if not overrides.tasks_dir and not cfg.tasks_dir:match("^[/~]") then
        local cwd = tmio.realpath(".")
        local base = root_dir or tmio.realpath(overrides.start_dir or ".")
        local names = { cfg.tasks_dir }
        if not (local_cfg.tasks_dir or global_cfg.tasks_dir) then names[2] = M.LEGACY_TASKS_DIR end

        local function path_in(dir, name)
            return (dir == nil or dir == cwd) and name or (dir .. "/" .. name)
        end
        local function existing_in(dir)
            for _, name in ipairs(names) do
                if tmio.dir_exists(path_in(dir, name)) then return path_in(dir, name) end
            end
        end

        local main = base and main_checkout_above(base)
        cfg.tasks_dir = existing_in(base) or (main and existing_in(main)) or path_in(base, cfg.tasks_dir)
    end

    cfg.active_path    = cfg.tasks_dir .. "/" .. cfg.active_file
    cfg.future_path    = cfg.tasks_dir .. "/" .. cfg.future_file
    cfg.completed_path = cfg.tasks_dir .. "/" .. cfg.completed_file

    return cfg
end

return M
