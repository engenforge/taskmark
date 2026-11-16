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
