# Completed Archive

## 2026-11

- [x] +parallel +taskmark tm from an in-tree linked worktree stops at that worktree's checked-out `.taskmarkrc` and resolves a relative `tasks_dir` against the worktree, where an orphan task directory does not exist (`no such file: X/active.tm.md`; tm 0.5.0, id:par03). Fix in taskmark: resolve it against the enclosing main checkout, as the search without a `.taskmarkrc` already does. Then drop the tracked-`.taskmarkrc` refusal from `project.stream_tasks_problem`. id:30zxh

- [x] +parallel +taskmark tm has no command to change a task's payload text, so payload edits are made with a file tool outside `.tm.lock` and can discard another session's change. `taskmark_workflow.md` ("Parallel streams") works around it by taking the lock by hand. Fix in taskmark: a command that replaces or appends a task's payload from stdin under the lock; then replace the workaround in the document. id:c576n

- [x] +test @lua Regression test: tm run from a code worktree nested in its own repository uses the main checkout's tasks id:8g0yt
    > **Context:** agx runs parallel work streams as linked git worktrees inside the main checkout (`build/<name>` on branch `stream/<name>`) and relies on `tm`, run there with no path arguments, reading and writing the main checkout's `.tasks/`. This works in tm 0.5.0 because `tmconfig.is_git_boundary` does not treat a linked worktree whose main checkout is an ancestor as a boundary, but no test pins it: `upward_worktree` in `tests/tmconfig_test.lua` only runs `tm` from inside the mounted tasks worktree. Verified by hand on 2026-11-16 (agx task id:par01).
    > **Requirements:**
    > - Fixture: a repository with one commit, `tm init --orphan`, and two linked worktrees `build/s1` and `build/s2` on their own branches (`build/` ignored).
    > - From `build/s1` with no path arguments: `tm list`, `tm next` and `tm validate` use `<main>/.tasks`; `tm add` and `tm done` change `<main>/.tasks/active.tm.md` and create nothing under `build/s1`; `tm sync` commits to the tasks branch.
    > - Concurrent writers: several `tm add` and one `tm done` started at once from `build/s1` and `build/s2` all land (expected task counts, file passes `tm validate`); two concurrent `tm sync` leave the tasks worktree clean.
    > - Pin the tracked layout as it behaves today: with a committed `.taskmarkrc` holding `tasks_dir: doc/tasks`, `tm add` from `build/s1` writes the worktree's own `build/s1/doc/tasks` and not the main checkout's, and `--tasks-dir <main>/doc/tasks` reaches the main checkout's. If that behaviour is later changed on purpose, this case is the one to update.
    > - Skip with the existing "git is not installed" message when git is absent, and run hermetically as the other worktree cases do.
    > **Files:** `tests/tmconfig_test.lua` (or `tests/tmsync_test.lua` for the sync cases).
    > **Verify:** `make test` passes; the new cases fail if `is_git_boundary` is changed to treat an in-tree linked worktree as a boundary.
    > **Completed:** 2026-11-16 git:1a82d1d

- [x] +validator @lua tm validate --fix: dedent a task block indented one to three spaces id:qspwd
    > **Context:** A task block committed with a two-space indent (tasks branch commit 0b630e8) failed `tm validate` with V7 on the task line and V8 on each payload line, and `tm validate --fix` left it alone: `fix_document` in `src/tmval.lua` re-indents lines only once it is inside a task, and an indented task line is never classified as a task. The block had to be dedented by hand on 2026-11-16 (id:8g0yt).
    > **Requirements:**
    > - `--fix` recognises a task line indented one to three spaces and removes that indent from it and from the payload lines beneath it, so the payload lands on the four-space column.
    > - A line indented four or more spaces is left alone: CommonMark reads it as an indented code block.
    > - Lines inside a fenced code block in the payload keep their content; only the block's shared indent is removed.
    > - Add the repair to the list in `doc/tm.1.scd` and regenerate `doc/tm.1`.
    > **Files:** `src/tmval.lua`, `tests/fixtures` or `tests/tmval_test.lua`, `doc/tm.1.scd`, `doc/tm.1`.
    > **Verify:** `make test` passes; a file holding the block as committed in 0b630e8 is reported `[FIXED]` and then validates.
    > **Notes:** The repair was withdrawn the same day in git:5f9f59c: an indented task line may be a sub-item, so `--fix` leaves it and V7 names it instead. See id:x1sb8.
    > **Completed:** 2026-11-16 git:315817a

- [x] +validator @lua tm validate --fix: say so when a repair was attempted and nothing was written id:fnfgx
    > **Context:** When `tm validate --fix` cannot make a file conform, it prints the same `[FAIL]` lines as plain `tm validate` and exits 1, with nothing to show that a repair was tried or that the file was left untouched. Seen on 2026-11-16 with the indented task block of id:qspwd.
    > **Requirements:**
    > - After the remaining `[FAIL]` lines, print one line naming the file and saying that `--fix` could not repair it and wrote nothing.
    > - Exit status stays 1, and the file stays byte-for-byte unchanged.
    > - Decide whether the lines reported are the errors left after the attempted repair (as today) or the original ones, and say which in the man page.
    > **Files:** `src/tmval.lua`, `tests/tmval_test.lua`, `doc/tm.1.scd`, `doc/tm.1`.
    > **Verify:** `make test` passes; a new case covers an unrepairable file under `--fix`.
    > **Completed:** 2026-11-16 git:e0c6a7c

- [x] +cli @lua Warn when list, next, id, add or done read a task file holding an indented task line they skip id:gq96c
    > **Context:** With the active file holding only an indented task block (see id:qspwd), `tm list` and `tm next` reported no pending tasks and `tm id` stamped a task in another file, none of them hinting that the active file held a task they could not read. The task looked finished or missing when it was only malformed.
    > **Requirements:**
    > - When a command that reads tasks meets a line that would be a task line but for one to three leading spaces, it prints a warning on standard error naming the file and line and pointing to `tm validate`.
    > - The warning does not change the exit status or standard output, so scripts reading `tm list` are unaffected.
    > - Covers `list`, `next`, `id`, `add`, `done` and `move`; one shared check, not one per command.
    > - Does not run the full validator on every command: only this one cheap line test.
    > **Files:** `src/tmmutate.lua`, `src/tmid.lua`, `src/tmscan.lua`, `tests/tmmutate_test.lua`, `tests/tmid_test.lua`.
    > **Verify:** `make test` passes; new cases cover the warning and an unchanged exit status and standard output.
    > **Completed:** 2026-11-16 git:1f72b69

- [x] +cli @lua tm move prints the indented-task-line warning twice for the source file id:x3dd2
    > **Context:** `tm move` calls `read_file` in `src/tmmutate.lua` twice on the source file, and the warning of id:gq96c is emitted inside `read_file`, so a source file holding an indented task line is reported twice. Found in review on 2026-11-16; the test in `tests/tmmutate_test.lua` checks only that the warning is present.
    > **Requirements:**
    > - Each indented task line is reported once per file per command, for every command that warns.
    > - The wording does not claim a line "was skipped" when it was never a candidate task, such as a checkbox nested under a prose bullet: say what the line is and point to `tm validate`.
    > **Files:** `src/tmmutate.lua`, `tests/tmmutate_test.lua`.
    > **Verify:** `make test` passes; a new case counts one warning per line for `tm move`.
    > **Completed:** 2026-11-16 git:83fb465

- [x] +validator @lua tm validate --fix: remaining errors carry line numbers of the unwritten repair, not of the file id:bxv8h
    > **Context:** When `--fix` cannot make a file conform it prints the errors left after the attempted repair (id:fnfgx), numbered against the repaired document it never wrote. A repair that adds or removes lines shifts them: with a leading frontmatter block and an unclosed fence, plain `tm validate` reports `Line 11: V12` and `--fix` reports `Line 8: V12` for the same unchanged file. Found in review on 2026-11-16.
    > **Requirements:**
    > - Every line number `--fix` prints for a file it did not write matches that file on disk.
    > - Choose between reporting the original errors and mapping the remaining ones back to their source lines, and state the choice in the man page.
    > - The unrepairable-file test asserts that the "wrote nothing" line comes after the `[FAIL]` lines, which it does not check today.
    > **Files:** `src/tmval.lua`, `tests/tmval_test.lua`, `doc/tm.1.scd`, `doc/tm.1`.
    > **Verify:** `make test` passes; a new case uses a file whose repair changes its line count and checks the reported numbers against the file.
    > **Completed:** 2026-11-16 git:dafdf85

- [x] +validator @lua tm validate --fix: decide whether an indented task block beneath a task is still folded into its payload id:x1sb8
    > **Context:** The repair of id:qspwd was withdrawn in git:5f9f59c because `--fix` cannot tell a misplaced task from a sub-item. The older behaviour still guesses the other way: a task line indented one to three spaces beneath a task becomes a bullet in that task's payload and loses its checkbox, and its own payload lines follow it there. So a task block indented by accident after another task is folded into the task above and reported `[FIXED]`. The man page states this as of git:5f9f59c.
    > **Requirements:**
    > - Decide whether `--fix` keeps converting such a line or leaves it alone so the file fails with the V7 message and nothing is written.
    > - If it keeps converting, a line that directly follows the task (a tight sub-checklist) and one that follows a blank line may be treated differently; say which in the man page.
    > - Pin the chosen behaviour with a test either way: neither case is covered today.
    > **Files:** `src/tmval.lua`, `tests/tmval_test.lua`, `doc/tm.1.scd`, `doc/tm.1`.
    > **Verify:** `make test` passes; the new cases cover an indented task line directly beneath a task and one after a blank line.
    > **Completed:** 2026-11-16 git:d796090

- [x] +cli @lua tm sweep reads task files without the indented-task-line warning id:6m0th
    > **Context:** `tm sweep` reads task files through its own reader (`src/tmsweep.lua`), not `read_file` in `src/tmmutate.lua`, so it does not print the warning of id:gq96c. A completed task whose line is indented one to three spaces is left unswept without a word. Found in review on 2026-11-16; id:gq96c did not list `sweep`.
    > **Requirements:**
    > - `tm sweep` prints the same warning on standard error for the files it reads, with exit status and standard output unchanged.
    > - The check and its wording are shared with the other commands, not copied.
    > **Files:** `src/tmsweep.lua`, `src/tmmutate.lua` or `src/tmscan.lua`, `tests/tmsweep_test.lua`.
    > **Verify:** `make test` passes; a new case covers the warning from `tm sweep`.
    > **Completed:** 2026-11-16 git:204922b

- [x] (A) +io @lua Runtime hardening: collision-safe atomic writes in `src/tmio.lua`
    > **Context:** `tmio.write_file_atomic` currently uses a static `path .. ".tmp"` filename. If multiple processes, sub-agents, or test runs write concurrently, they can collide or clobber each other's temporary files.
    > **Requirements:** Replace static `.tmp` suffix with a unique temporary file path incorporating PID and timestamp/random token (or `os.tmpname()` within target directory to ensure atomic cross-link rename on the same filesystem). Preserve document newline detection and atomic rename behavior.
    > **Files:** `src/tmio.lua`, `tests/tmio_test.lua`.
    > **Verify:** `make test` passes 100%; unit test confirms concurrent/repeated atomic writes do not collide.
    > **Completed:** 2026-11-08 git:e5c61e7

- [x] (A) +spec @lua Spec & grammar evolution: transition to pure CommonMark (SPEC-TASKMARK-04)
    > **Context:** YAML frontmatter blocks (`---`) in `.tm.md` files introduce syntax friction for AI agents and human editors, require an arbitrary `updated:` date field that frequently becomes stale, and complicate the parser stack. Moving to pure CommonMark eliminates frontmatter from task files, simplifies `tmscan.lua`, and drops frontmatter maintenance from `tmval.lua` and `tmsweep.lua`. Furthermore, removing the unimplemented "Hub and Spoke" architecture scopes the specification cleanly to self-contained Taskmark directories.
    > **Requirements:**
    > - Remove frontmatter requirements from task documents; task files start immediately with `#` or `##` CommonMark headings.
    > - Retain `src/tmmeta.lua` solely for parsing `.taskmarkrc` static workspace configuration.
    > - Simplify `src/tmscan.lua` to scan from line 1 without skipping frontmatter headers.
    > - Update `src/tmval.lua` to validate pure CommonMark task documents without requiring frontmatter.
    > - Incorporate Rule V13 lazy-continuation boundary enforcement (prose must not directly follow a payload without a blank line).
    > - Update `src/tmsweep.lua` / `src/tmsweep_core.lua` to append completed tasks under chronological headings (`## YYYY-MM`) without requiring or mutating frontmatter dates, settling archive tail trailing blank-line normalization.
    > - Scope the specification strictly to self-contained Taskmark directories: remove normative global Hub concepts from `doc/taskmark_spec.md`.
    > - Simplify `src/tmconfig.lua`: remove unused hub configuration defaults (`.tasks` default implemented in main).
    > - Update `doc/taskmark_spec.md` to `SPEC-TASKMARK-04`, and update fixture corpus and tests.
    > **Verify:** `make test` and CommonMark oracle pass cleanly; all fixtures updated and conforming.
    > **Completed:** 2026-11-08 git:017307a

- [x] (A) +cli @lua AI & CLI ergonomics: atomic task mutations, compact listings, and ephemeral hashes
    > **Context:** AI coding agents and human developers frequently encounter formatting or line-drift errors when manually splicing task lines and completed blocks into Markdown files. A CLI mutation suite prevents formatting errors and saves AI context tokens. Runtime ephemeral hashing provides exact CLI handles without polluting Markdown files with sequential numbers or ID counters.
    > **Requirements:**
    > - Implement runtime ephemeral task hashing in `tm` / `tmscan.lua`: compute a deterministic 4-character hex hash (e.g. DJB2/FNV-1a) of the normalized task summary on the fly. Normalization MUST exclude the checkbox state so a task keeps its handle across `tm done`. Four hex digits collide often enough (~26% for some pair among 200 tasks) that an ambiguous handle must be rejected with the candidates listed, and a longer prefix of the full hash accepted, git-style.
    > - Implement `tm list [--pending|--all]`: uses `tmscan.lua` to stream compact single-line task summaries with 4-char hash prefixes (e.g. `[f4a1] (A) Task text`) without payload blocks to preserve LLM token context.
    > - Implement `tm done <hash-or-pattern> [--git HEAD]`: locates the target pending task in `active.tm.md` by 4-char hash or substring match, marks it `- [x]`, resolves completion date and current git SHA, appends compliant 4-space `> **Completed:**` payload, and saves atomically.
    > - Implement `tm move <hash-or-pattern> --from <file> --to <file>`: non-destructive copy-then-delete task promotion from `future.tm.md` to `active.tm.md` (write the destination first, as sweep does, and hold `tmio.with_lock`).
    > - Implement `tm add <task-text> [--section <name>]`: safely appends a task under the target heading.
    > - Ensure `completed.tm.md` is maintained in strict reverse chronological order: the most recently completed sections (e.g. `## YYYY-MM`) and individual completed tasks are placed at the top of the file/section, allowing humans and AI agents to inspect the latest work immediately without scrolling to the end of a long file.
    > - Preserve inverted traceability: tasks link to git commits via the spec's `git:<sha>` form in the `Completed` field, with zero task numbering syntax in Markdown files.
    > **Files:** `src/tm`, `src/tmscan.lua`, `src/tmsweep.lua`, `tests/tmmutation_test.lua` (or similar), man pages.
    > **Verify:** End-to-end CLI unit and integration tests; `tm validate` passes on mutated files; verify reverse-chronological order in `completed.tm.md`.
    > **Completed:** 2026-11-08 git:368c79e

- [x] (B) +git @workflow Orphan Git branch topology and worktree integration
    > **Context:** Storing task tracking files directly in the main codebase branch introduces commit noise and pull-request churn. Mounting an orphan `tasks` branch into `.tasks/` via `git worktree add` isolates task history from primary code history.
    > **Requirements:**
    > - Add `tm init --orphan [branch]` command to automate initializing an orphan branch, ignoring `.tasks` on `main`, configuring `tasks_dir: .tasks` in `.taskmarkrc`, and mounting `.tasks` as a sub-worktree.
    > - Formally document the `.tasks/` orphan worktree pattern and cross-branch `git: <sha>` commit references in `doc/taskmark_spec.md`.
    > - Provide optional `tm sync` / auto-commit helper to commit changes in `.tasks/` to the orphan branch.
    > **Verify:** Clean worktree initialization, end-to-end task mutations on mounted worktree, and validation that `git status` on `main` ignores `.tasks/`.
    > **Completed:** 2026-11-08 git:54c6cf4
