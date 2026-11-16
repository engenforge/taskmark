# Current Sprint

- [ ] +parallel +taskmark tm from an in-tree linked worktree stops at that worktree's checked-out `.taskmarkrc` and resolves a relative `tasks_dir` against the worktree, where an orphan task directory does not exist (`no such file: X/active.tm.md`; tm 0.5.0, id:par03). Fix in taskmark: resolve it against the enclosing main checkout, as the search without a `.taskmarkrc` already does. Then drop the tracked-`.taskmarkrc` refusal from `project.stream_tasks_problem`. id:30zxh

- [ ] +parallel +taskmark tm has no command to change a task's payload text, so payload edits are made with a file tool outside `.tm.lock` and can discard another session's change. `taskmark_workflow.md` ("Parallel streams") works around it by taking the lock by hand. Fix in taskmark: a command that replaces or appends a task's payload from stdin under the lock; then replace the workaround in the document. id:c576n
