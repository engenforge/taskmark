# Current Sprint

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
