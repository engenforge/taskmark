# Changelog

All notable changes to Taskmark and the underlying task specification are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

### Added
- `tm check-order [--tasks-dir DIR] [file...]` flags pending task file-order inversions against `Depends:` (a pending task above its pending dependency in the same file) and priority flags (a higher-priority task below a lower-priority or unprioritized task that is not a transitive dependency). Completed tasks are ignored; exits 0 when clean, 1 when inversions are found.
- `tm reorder [--from FILE] [--to FILE] [--section SECTION | --before TASK | --after TASK] [--tasks-dir DIR] [--stdin | <handle>...]` atomically reorders or batch-moves multiple tasks in the given order under `.tm.lock`, preserving full payloads and formatting. Refuses empty, unknown, ambiguous, or duplicate handles, or resulting files that fail `tm validate`.
- A `Conflicts` field (`> **Conflicts:** id:m3x8a`) keeps two tasks from being in progress together. Written on either task, it holds for both: while one is claimed, `tm next` and `tm next --claim` pass over the other and say why on standard error, `tm claim` refuses it without `--force`, and `tm tree` marks it `(conflicts: id:...)`. `tm validate` warns when the field names no `id:`.
- `tm overview` lists the tasks of every repository under a workspace directory, grouped by repository, and takes the filters of `tm list`. The workspace is given with `--workspace DIR` or the `workspace` key of the global configuration file (never `.taskmarkrc`).
- `tm check-refs` reports `<repo>:<id>` citations that name no task in that repository of the workspace, exiting 1 if there are any, and lists open tasks whose every cited task is completed, as candidates to close. It checks the current project, or every repository with `--all`.
- The `workspace-skip` key of the global configuration file names directories, such as `archive build`, that `tm overview` and `tm check-refs` do not search, at any depth below the workspace.
- `tm next --all` lists every ready task, one line each in the order `tm next` would offer them (priority flag first, then position). Cannot be combined with `--claim`.
- `tm tag <handle> [+TAG|@TAG]... [--remove TAG]...` adds or removes `+project`/`@context` tags on a task's own line under `.tm.lock`, matching whole tokens outside inline code spans and refusing the write if the task would stop validating.
- `tm search <text> [--all] [TAG...] [file...]` lists the tasks whose line or payload contains the text (literal, case-insensitive), with the file and line of each match, so a task is found without reading or grepping the task files.
- `tm next` without `--claim` reminds the caller on standard error to claim the task before starting, since parallel sessions only stay apart when every session claims.
- `tm tree [--pending|--all] [--ascii] [--not TAG]... [TAG...]` displays a top-down dependency forest (blocker to unblocked) with handles shown without brackets, separating independent chains of work and flagging `(ready)` / `(claimed: VALUE)` state, diamond cross-references, cycles, and external or unknown blockers.

### Changed
- `tm release` now checks the caller's name (from `--as`, `$TM_CLAIMANT`, or the Git branch) against the `Claimed` field and exits 1 without modifying the file when another session holds the claim. A script that releases a claim made under another name now needs `--as <holder>` or `--force`. Claims without a name can still be released by anyone; two sessions on the same branch that name nothing look like one session.
- **Specification (SPEC-TASKMARK-07):** extends SPEC-TASKMARK-06 without changing its grammar or rules V3–V14; registers the `Conflicts` labeled field (§4.4.2) and defines how selection and claiming treat it (§5.1, §5.1.1).
- **Specification (SPEC-TASKMARK-07, §4.4.2 & §5.1.1):** clarified that a `Claimed` field's claimant never affects selection, and that a tool may compare it only to refuse dropping a claim made under another name (unnamed claims can be dropped by anyone). Notes that two sessions on the same Git branch that name nothing look like one session. Grammar and validator rules are unchanged.

### Fixed
- `tm id`, `tm add`, `tm tree` and the dependency lookup of `tm next` no longer count a task file twice when it is named by a different path than the configured one (`tm id active.tm.md` inside a mounted `.tasks/`), which reported every identifier as carried by two tasks.

---

## [0.6.0] - 2026-11-16

### Added
- `tm validate` emits non-fatal `[WARN]` lines for a malformed `Claimed` value (not starting with `YYYY-MM-DD`) and for a second `Claimed` field on one pending task.
- `tm list --claimed` and `tm list --unclaimed` narrow the listing to pending tasks with or without a `Claimed` field.
- `tm next --claim [--as NAME]` selects the next ready task and stamps its `Claimed` field in one step under `.tm.lock`.
- `tm claim <handle>` and `tm release <handle>` stamp and clear a task's `Claimed` field under `.tm.lock`. The claimant is taken from `--as NAME`, `$TM_CLAIMANT`, or the current Git branch of the working directory (never the login name); `--force` replaces an existing claim.
- `tm payload <handle>` prints a task's payload without its indent; `--append` adds standard input beneath it and `--replace` puts standard input in its place. The write is made under `.tm.lock`, so a payload edit no longer has to be made with an editor that can discard a concurrent `tm` change, and it is refused if the task would no longer validate.
- `tm list`, `tm next`, `tm id`, `tm add`, `tm done`, `tm move` and `tm sweep` warn on standard error when a task file holds a task line indented one to three spaces, which they do not read as a task. Standard output and the exit status are unchanged.

### Changed
- `tm done` removes any `Claimed` field in the same write that stamps `Completed`; `tm list` appends ` (claimed: VALUE)` to claimed pending tasks.
- `tm next` no longer returns a claimed task, and when claimed tasks were passed over and nothing else is ready, its standard-error note reports how many are claimed and points to `tm list`.
- **Specification (SPEC-TASKMARK-06):** extends SPEC-TASKMARK-05 without changing its grammar or rules V3–V14; registers the `Claimed` labeled field (§4.4.2) to record that a session has taken a task (`> **Claimed:** YYYY-MM-DD [claimant]`). §4.3 notes that `Claimed` joins `Depends` as payload content selection reads; §5.1 states that selection passes over claimed tasks for every session and that a claim neither satisfies nor blocks `Depends`; §5.1.1 defines atomic selection and claiming under lock, claim removal on completion or release, no automatic expiry, visibility limits across clones, and why a labeled field is used; §1.5 lists a malformed `Claimed` value among validator warnings.
- `tm validate --fix` says so when it could not repair a file and wrote nothing, after the file's original errors.
- `tm validate --fix` leaves a 1–3 space indented checkbox line after a blank line alone so the file fails with V7 and writes nothing, while one directly beneath a task still becomes a bullet in that task's payload.
- Rule V7's message for a task line indented one to three spaces names it as one and gives both remedies: column 0 for a task, a payload for a sub-item.
- `tm list --all` marks pending tasks with `[ ]`, as it marks completed ones with `[x]`, so each line states its task's status. Plain `tm list` and `tm next` are unchanged.
- `tm move` without `--from` falls back to `active.tm.md` when the task is not in `future.tm.md`, and without `--to` puts the task in the file holding the `--before`/`--after` anchor, so reordering within `active.tm.md` needs no file flags. Its output names the source file when it differs from the destination, and a task-not-found error names the files searched.

### Fixed
- In a linked worktree nested in its own repository, a committed `.taskmarkrc` no longer makes `tm` look for the task directory inside that worktree when it exists only in the main checkout (an orphan-branch task directory): `tm` uses the main checkout's, as it already did without a `.taskmarkrc`. A task directory that exists in the worktree is still used.

---

## [0.5.0] - 2026-11-11

### Added
- Task identifiers: `tm add` stamps each new task with a random five-character identifier on its line (`id:k7q2x`) that never changes and is never reused, and `tm id` stamps pending tasks that lack one. `tm list` shows the identifier as the task's handle, and `tm done` and `tm move` accept it. An identifier already in the text, such as one carried over from an existing scheme, is kept, and refused if already in use.
- `tm next` prints the task to start: the first pending task with no unmet `Depends`, flagged priorities first.
- `tm add` and `tm move` take `--before TASK` and `--after TASK` to place a task next to another, across headings.
- `tm check-shas` reports `git:<sha>` citations that no longer name a commit, or with `--branch REF` are not reachable from it; `tm remap OLD NEW [OLD NEW...]` replaces citations of rewritten commits in every task file.
- `tm list` and `tm next` filter by tag: `tm list +api @backend --not @review`.
- `tm validate` prints non-fatal `[WARN]` lines for a malformed `Created`, `Due`, or `Completed` value, a `**Key:**` inside a field's value, and an identifier carried by two tasks. Completed tasks are checked only for their `Completed` stamp.

### Changed
- **Specification (SPEC-TASKMARK-05):** every SPEC-TASKMARK-04 document still conforms; the grammar and rules V3-V14 are unchanged. Adds the optional task identifier (§4.3.3) and the registered `Depends` key (§4.4.2). §5.1 now states that position is the order of work, how a priority flag and dependencies affect it, and the `@review` convention for work awaiting review. §6.1 clarifies that "fits on one screen" means the task lines, and that headings divide work by time while other axes are tags. §4.3.3 also covers carrying over an existing numbering scheme and adopting identifiers in a project with completed work; §4.4.2 says a `Depends` value may carry free text, which tools ignore. §5.1 covers a review that sends a task back, that headings do not gate selection, and where a new task goes. §10.3 permits citing an identifier in a commit message and describes remapping stamped hashes after a squash.
- `tm validate` colours its output only when standard output is a terminal and `NO_COLOR` is unset; piped and captured output is plain text.
- Rule V7's message for an indented line outside a task names the likely cause (a wrapped prose or list line) instead of calling it a payload line.
- Local `.taskmarkrc` configuration is now discovered by searching upward from the current working directory to the enclosing Git repository or worktree root. Relative paths inside `.taskmarkrc` resolve relative to the directory containing it, and default task paths inside a Git worktree resolve relative to the repository root.

### Fixed
- `tm init --orphan` no longer writes a redundant `.taskmarkrc` for the default `.tasks` directory.
- Commands operating on a nonexistent task directory fail immediately reporting that the directory does not exist, rather than sleeping through lock retries and falsely reporting that the directory is locked by another process.

---

## [0.4.0] - 2026-11-08

### Added
- `tm list`, `tm add`, `tm done`, and `tm move` for editing tasks from the command line, addressed by short handles derived from each task's text.
- `tm init --orphan [BRANCH]` and `tm sync` to keep task files on a separate Git branch mounted at `.tasks/`.
- Rule V14 reports leftover frontmatter in pre-0.4 files; `tm validate --fix` removes it.

### Changed
- **Specification (SPEC-TASKMARK-04):** task files are pure CommonMark with no frontmatter; hub-and-spoke concepts removed.
- Rule V13 requires a blank line between a task (or its payload) and following prose.
- Default task directory is `.tasks/` (was `doc/tasks/`, still used when it is the only one present).
- `completed.tm.md` and archive files are newest first; sweeps bucket under `## YYYY-MM`, or `## Sprint <id>` with `tm sweep --sprint <id>`.
- `tm archive` keeps the 2 newest sections in `completed.tm.md` (was 10).
- Commands that modify task files lock the task directory, so concurrent runs no longer lose updates.

### Removed
- `tm rotate` (use `tm sweep --sprint <id>`).
- Rules V1/V2 and the unused hub configuration keys.

### Fixed
- A failed write never replaces a task file, and concurrent writers no longer share a temp file.
- `tm validate --fix` preserves CRLF line endings.
- Symlinked task files keep their link when rewritten.
- The installed `VERSION` file is readable by all users.

---

## [0.3.0] - 2026-10-27

### Changed
- **Grammar Relaxation (SPEC-TASKMARK-03):**
  - **Rule V6 (Prose Lists):** Relaxed to permit top-level prose bullet lists (`*`, `+`) and ordered lists (`1.`) alongside standard tasks.
  - **Rule V8 (Payload Sub-lists):** Relaxed to allow sub-lists (indented 2 spaces relative to list items) and hanging continuation lines within active task payloads.
  - **Rule V10 (Multi-line Labeled Fields):** Relaxed to allow multi-line labeled fields using continuation lines prefixed with `    > `.
- **Auto-Repair Engine:** Updated `tm validate --fix` to normalize loose bullets and legacy Unicode `•` bullets to `*`, while preserving valid sub-lists and multi-line labeled fields without flattening.
- Updated specification ([`doc/taskmark_spec.md`](doc/taskmark_spec.md)), man pages ([`doc/tm.1.scd`](doc/tm.1.scd)), and tests to reference `SPEC-TASKMARK-03`.

---

## [0.2.1] - 2026-10-27

### Added
- **Validation Auto-Repair:** Introduced `tm validate --fix` to automatically repair common formatting inconsistencies (e.g. indentation, loose bullet styles).
- **Batch Validation:** Permitted `tm validate` to accept multiple file arguments in a single invocation.

---

## [0.2.0] - 2026-09-02

### Changed
- **Specification Migration (SPEC-TASKMARK-02):**
  - Standardized task file extension to `.tm.md` (`active.tm.md`, `future.tm.md`, `completed.tm.md`).
  - Migrated frontmatter from fenced JSON to a flat `key: value` subset (YAML-compatible) delimited by `---`.
  - Replaced section-level sprint rotation with task-level sweep (`tm sweep`) and sprint rollover (`tm rotate`).
  - Enforced a strict 4-space payload indentation rule aligned with list item content.
- **Pure Lua Single-Pass Scanner:** Introduced `src/tmscan.lua` to classify document lines in a single pass without building an AST or retaining whole files in memory.
- **Zero-Dependency Runtime:** Removed runtime AST parsing dependencies (`cmark-lua` / `dkjson.lua`). Lua C bindings are retained solely for the test suite's CommonMark oracle (`tests/commonmark_test.lua`).
- **Configuration Hierarchy:** Introduced two-file, per-key configuration resolution across global (`$XDG_CONFIG_HOME/taskmark/config`) and local (`.taskmarkrc`) config files.
- **Payload Filters:** Added `tm indent` and `tm dedent` payload filter subcommands for clean shell and scripting integration.

---

## [0.1.0] - 2026-08-27

### Added
- **Universal CLI (`tm`):** Introduced the installable `tm` command-line dispatcher with subcommands for `validate`, `sweep`, `rotate`, `archive`, and `init`.
- **System Installation:** Added `Makefile` targets for `install`, `uninstall`, and reproducible release packaging (`make dist`, `make dist-bin`).
- **Documentation:** Added `tm(1)` manual page authored in `scdoc` with roff generation.
- **Standards Adaptation:** Adapted `todo.txt` metadata conventions (priority flags `(A)`, tags `+project`, contexts `@context`, and due dates `due:YYYY-MM-DD`).
- **Archive Automation:** Automated aging of completed sprint sections into `archive/<YYYY>/<YYYY-MM>.tm.md`.

---

## Pre-Release / Specification Genesis - 2026-06-30 to 2026-08-26

- **2026-06-30:** Project inception and initial commit of `SPEC-MDTASK-01` specification, test corpus, and `tmval.lua` command-line validator.
- **2026-07-07:** Introduced the Hub-and-Spoke task topology: global hub (`~/tasks/`) and repository-level spoke with the 3-file lifecycle (`active.md`, `future.md`, `completed.md`).
- **2026-07-14:** Introduced automated sprint archiving (`tmsweep.lua`).
- **2026-08-27:** Standardized semantic versioning, MIT licensing, and standalone distribution under Engenforge LLC.
