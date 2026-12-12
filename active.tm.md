# Current Sprint

- [x] +claim @spec Specify task claiming: a `Claimed` field that selection passes over id:t1ewr
    > **Context:** `tm` has no claimed state: a task another session is working on is pending for everyone, and `tm next` is deterministic, so two parallel sessions (linked worktrees sharing the main checkout's `.tasks/`) get the same task. `.tm.lock` protects each write but nothing records that a task is taken. This task settles the design in the specification; id:vb6g7, id:hs2tw, id:7k6tn, id:gs33j and id:gj3qb implement it.
    > **Requirements:**
    > - §4.4.2: register the key `Claimed`, value `YYYY-MM-DD` optionally followed by free text naming the claimant (`> **Claimed:** 2026-11-16 stream/s1`). The claimant is for people; no tool compares it.
    > - §4.4.2 and §4.3: `Claimed` joins `Completed` and `Depends` as a key with lifecycle meaning, and is the second payload content selection reads, as a labeled field and never by searching text.
    > - §5.1: a pending task with a `Claimed` field is passed over by selection for every session, its claimant included. A claim does not satisfy or block a `Depends`: a dependency is unmet until the task is completed. `Claimed` on a completed task or in `future.tm.md` means nothing.
    > - New §5.1.1 "Claiming a Task" (not a new §5.2: later sections are cited by number in code and commits): a session claims before starting work; selecting and claiming MUST be one step under the tool's lock or the race remains; completing a task removes the claim; releasing removes the field; a claim never expires by rule, since selection must not depend on the clock, so a stale claim is released by a person or by the session that resumes.
    > - State the limits: a claim is visible to sessions sharing one task directory at once, and to other clones only after the task branch is committed and pushed (§10.2), so it does not arbitrate between clones.
    > - State why a field and not the alternatives: a tag such as `@claimed` has no value to carry the date and claimant, changes the task line that commits cite and text-derived handles hash, and would give one tag a meaning the grammar denies tags (§4.3.2); a third token such as `- [~]` breaks the grammar, CommonMark checkbox rendering and every existing reader. `@review` stays as it is: it is a queue a person filters on, not a lock.
    > - §1.5: a malformed `Claimed` value is listed among the warnings a validator MAY emit.
    > - The introduction's summary of what the revision adds mentions the claim.
    > - CHANGELOG `[Unreleased]`: a Specification entry.
    > **Decision:** Whether this stays an amendment to SPEC-TASKMARK-05 or becomes SPEC-TASKMARK-06 is the maintainer's. 04 to 05 was renamed for the identifier and `Depends`, an addition of the same kind, which argues for 06; the rename touches the spec header, `src/tm`, the validator messages and the tests, so do it as its own commit if chosen. Every 05 document conforms either way, and a 05 tool preserves the field but still selects a claimed task.
    > **Files:** `doc/taskmark_spec.md`, `CHANGELOG.md`.
    > **Verify:** `make test` passes (the spec's examples are checked by `tests/commonmark_test.lua` where built); every later task's requirement cites a sentence this one added.
    > **Completed:** 2026-11-16 git:3b3e144

    Rejected while planning, so they are not reopened without a reason:

    - A claims file beside the task files (`.tasks/claims`): a second source of truth outside the format, invisible to an editor and to a reader without `tm`.
    - Keeping the claim in the lock directory or anywhere unversioned: lost on `tm sync`, and not visible in the file a person reads.
    - Automatic expiry after N days: makes `tm next` depend on the date and silently hands a slow task to a second session.
    - Enforcing who may release: the claimant text is not an identity (two sessions on `main` share a branch name), so `tm release` is cooperative and `tm claim --force` exists.
    - Defaulting the claimant to the login name: task files are published, and the personal screen flags usernames.

- [x] +claim @lua tm claim and tm release: stamp and clear a `Claimed` field under the lock id:vb6g7
    > **Depends:** id:t1ewr
    > **Context:** The claim of §5.1.1 needs a command that writes it under `.tm.lock`; a hand edit can discard another session's change, as id:c576n found for payloads.
    > **Requirements:**
    > - `tm claim <handle-or-pattern> [--as NAME] [--force] [--file FILE] [--tasks-dir DIR]` stamps `> **Claimed:** YYYY-MM-DD NAME` into the leading run of labeled fields of a pending task in `active.tm.md`, placed exactly as `tm done` places `Completed` (after existing fields and their continuation lines, with the blank line V11 needs before freeform content). Prints `Claimed: [handle] summary`.
    > - Claimant: `--as NAME`, else `$TM_CLAIMANT`, else the current branch of the checkout `tm` is run from (`stream/s1` in a linked worktree; via `tmgit.branch` on the working directory, not on the tasks directory, whose branch is always `tasks`), else nothing, leaving the date alone. Never the login name. A NAME holding a newline or `**Key:**` is refused.
    > - A task that already carries `Claimed` is refused with exit status 1 and a message quoting the existing value; nothing is written. `--force` replaces the field in place.
    > - A completed task is refused as `tm done` refuses one ("already completed"); not-found and ambiguous queries go through `report_failure`.
    > - `tm release <handle-or-pattern> [--file FILE] [--tasks-dir DIR]` removes the `Claimed` field and its continuation lines, and a blank line left directly beneath the task line by the removal. Prints `Released: [handle] summary`. A task with no claim exits 1 saying so. It does not check who claimed.
    > - Both hold the lock for the whole read-modify-write and leave none behind on failure, and read `Claimed` anywhere in the payload outside fenced code (§4.4.2: a reader searches the whole payload).
    > - One shared field reader: lift the fence-aware walk in `tmid.depends` into a function that returns a named field's line span and value, and have `depends`, the `Completed` lookup in `M.done` and the claim code use it, rather than a third copy.
    > - Dispatch and help: `src/tm` command table and top-level help, `USAGE` and option parsing in `tmmutate.run` (`--as` is a value option, `--force` applies only to `claim`), `doc/tm.1.scd` entries for both commands and regenerated `doc/tm.1`, README command table, CHANGELOG.
    > **Files:** `src/tmmutate.lua`, `src/tmid.lua` or `src/tmscan.lua`, `src/tm`, `tests/tmmutate_test.lua`, `doc/tm.1.scd`, `doc/tm.1`, `README.md`, `CHANGELOG.md`.
    > **Verify:** `make test` and `make man-check` pass. New cases in `tests/tmmutate_test.lua`, written first and seen failing: claim on a task with no payload, with a field run, and with freeform content only (file validates after each); claimant from `--as`, from `TM_CLAIMANT`, from the branch (suite starts with `require("testgit").isolate()`), and none outside git; second claim refused and file byte-identical; `--force`; release restores the file byte-for-byte to its state before the claim in all three payload shapes; release of an unclaimed task; a `Claimed` line inside a payload fence is not a claim; six concurrent `tm claim` runs on one task give exactly one success.
    > **Completed:** 2026-11-16 git:5140ac7

- [x] +claim @lua tm next passes over claimed tasks; tm next --claim selects and claims in one locked step id:hs2tw
    > **Depends:** id:vb6g7
    > **Context:** This is the change that closes the race. `tm next` followed by `tm claim` is two steps, and two sessions can both read the same answer between them; selection and the claim have to happen inside one lock.
    > **Requirements:**
    > - `M.next` passes over a pending task that carries a `Claimed` field (§5.1), whoever claimed it. Priority, position, tag filters and `Depends` are otherwise unchanged, and a claimed dependency is still unmet.
    > - `tm next --claim [--as NAME]` selects as `tm next` does and stamps the claim on the selected task inside one `tmio.with_lock`, reusing the stamping function of id:vb6g7. Standard output is the same one line as `tm next`, so a script reads the handle the same way.
    > - When no task is ready, nothing is written; standard output is empty and the exit status stays 0, as for `tm next` today.
    > - When claimed tasks were passed over and nothing else is ready, the `no task is ready` line on standard error adds how many are claimed and points to `tm list`, so a stale claim is not mistaken for an empty queue.
    > - `--claim` and `--as` are refused on commands other than `next` (and `--as` on `claim`), with that command's usage line.
    > - `USAGE.next`, `doc/tm.1.scd` and regenerated `doc/tm.1`, README session-start step, CHANGELOG (under Changed: `tm next` no longer returns a claimed task).
    > **Files:** `src/tmmutate.lua`, `tests/tmmutate_test.lua`, `doc/tm.1.scd`, `doc/tm.1`, `README.md`, `CHANGELOG.md`.
    > **Verify:** `make test` and `make man-check` pass. New cases, written first: `tm next` skips a claimed first task and a claimed `(A)` task; a task depending on a claimed, pending task is not ready; `tm next --claim` twice in sequence returns two different tasks; N concurrent `tm next --claim` runs over N ready tasks print N distinct handles, every task carries exactly one `Claimed` field, and the file validates; with one ready task and several concurrent runs exactly one prints a task; the standard-error note when everything left is claimed; `tm next` after `tm release` returns the task again.
    > **Completed:** 2026-11-16 git:5140ac7

- [x] +claim @lua tm done clears the claim; tm list shows it id:7k6tn
    > **Depends:** id:vb6g7
    > **Context:** A claim means "being worked on", so it must end when the task does, and a person looking at the queue needs to see which tasks are taken and by whom without opening the file.
    > **Requirements:**
    > - `tm done` removes the task's `Claimed` field in the same write that stamps `Completed` (§5.1.1), so a completed record never carries a stale claim. It does not check who claimed. A task with no claim behaves exactly as today.
    > - `tm list` appends ` (claimed: VALUE)` to the line of a pending task that carries a claim, VALUE being the field's value. Lines of unclaimed tasks are byte-for-byte unchanged, in both the default and `--all` forms. A completed task's leftover hand-written `Claimed` is not shown.
    > - `tm list --claimed` and `tm list --unclaimed` narrow the listing to pending tasks with and without a claim; they combine with tag filters and are refused on other commands.
    > - `tm move` and `tm sweep` need no change, but pin it: a claimed task moved within or between files keeps its field, and a sweep carries a completed task's payload unchanged.
    > - `doc/tm.1.scd` (done, list) and regenerated `doc/tm.1`, README, CHANGELOG.
    > **Files:** `src/tmmutate.lua`, `tests/tmmutate_test.lua`, `doc/tm.1.scd`, `doc/tm.1`, `README.md`, `CHANGELOG.md`.
    > **Verify:** `make test` and `make man-check` pass. New cases, written first: done on a claimed task leaves `Completed` and no `Claimed`, and the file validates, for a claim that is the only payload line, one in a field run, and one followed by freeform content; list output with and without claims; `--claimed`, `--unclaimed` and their combination with a tag; move keeps the claim.
    > **Completed:** 2026-11-16 git:5140ac7

- [x] +claim +validator @lua tm validate warns on a malformed `Claimed` value id:gs33j
    > **Depends:** id:t1ewr
    > **Context:** `tm next` passes over any task with a `Claimed` field, so a hand-written one with a mistyped value still takes the task out of the queue. §1.5 lets a validator warn about it without failing the document.
    > **Requirements:**
    > - `validate_warnings` reports a `Claimed` value that does not begin with a valid `YYYY-MM-DD` date, in the wording of the other date-field warnings, by extending `date_field_problem`. Text after the date is free and is not checked.
    > - A second `Claimed` field on one task is a warning: tools read the first.
    > - Completed tasks are not checked, as for every field but `Completed` (a completed task is a record).
    > - Warnings never change the exit status; no new V rule.
    > - The warning list in `doc/tm.1.scd` and the header comment of `src/tmval.lua`, regenerated `doc/tm.1`, CHANGELOG.
    > **Files:** `src/tmval.lua`, `tests/tmval_test.lua`, `doc/tm.1.scd`, `doc/tm.1`, `CHANGELOG.md`.
    > **Verify:** `make test` and `make man-check` pass. New cases in `tests/tmval_test.lua`, written first: a date alone and a date with a claimant are clean; a missing date, an impossible date and a claimant with no date each warn with exit status 0; two `Claimed` fields warn; the same lines on a completed task and inside a payload fence do not.
    > **Completed:** 2026-11-16 git:5140ac7

- [x] +claim +test @lua Parallel sessions in linked worktrees each claim a different task; document the workflow id:gj3qb
    > **Depends:** id:hs2tw id:7k6tn
    > **Context:** The failure this work answers happens between sessions in linked worktrees (`build/<name>` on `stream/<name>`) that share the main checkout's `.tasks/`. id:8g0yt pinned concurrent `tm add` and `tm done` there; the claim needs the same end-to-end case, and the session instructions still tell an agent to run plain `tm next`.
    > **Requirements:**
    > - In the nested-worktree fixture of id:8g0yt (`tests/tmconfig_test.lua`): `tm next --claim` started at once from `build/s1` and `build/s2` prints two different tasks; each `Claimed` value names its own worktree's branch; the fields are in `<main>/.tasks/active.tm.md` and nothing is created under either worktree; `tm done` from `build/s1` clears only its own task's claim; `tm sync` commits the claims to the tasks branch and leaves the tasks worktree clean.
    > - Skips with the existing "git is not installed" message when git is absent, and runs hermetically (`testgit.isolate()`).
    > - README: the workflow section's session start becomes `tm next --claim`, with `tm release` for abandoning a task and `tm list --claimed` for finding a stale claim; the "Safe Concurrent Writes" feature line mentions claims.
    > - `AGENTS.md` task-tracking paragraph: `tm next --claim` for the task to start, `tm release <handle>` when stopping without finishing.
    > - `tm` top-level help text for `next` mentions `--claim`.
    > **Files:** `tests/tmconfig_test.lua`, `README.md`, `AGENTS.md`, `src/tm`.
    > **Verify:** `make test` passes, also in an extracted source tarball without git on PATH (the new cases skip). The new cases fail when `--claim` is changed to select outside the lock.
    > **Completed:** 2026-11-16 git:5140ac7

- [x] +tree @lua Add `tm tree` command to display task dependency chains without brackets around IDs id:br241
    > **Completed:** 2026-11-17 git:18e54a6

- [x] +cli tm search: find tasks by text in their line or payload, with file and line id:ezhdy
    > **Completed:** 2026-12-12 git:f9ad482

- [x] +claim tm next without --claim reminds the caller on stderr to claim the task (transcripts: plain next outnumbered next --claim more than 100 to 1) id:p8vy7
    > **Completed:** 2026-12-12 git:f9ad482

- [x] +cli tm id and other multi-file commands counted a task file twice when named by a different path than the configured one id:qg62m
    > **Completed:** 2026-12-12 git:f9ad482
