tm(1)

# NAME
tm - universal taskmark utility

# SYNOPSIS
*tm* <command> [options]

# DESCRIPTION
*tm* is the command-line interface for SPEC-TASKMARK-07 taskmark files. It
provides subcommands for atomic task mutations, compact task listings
addressed by task identifier, sweeping completed tasks between task documents in
strict reverse chronological order, archiving aged-out sections, validating
files for spec compliance, and filtering arbitrary text into and out of a
payload block. The specification it implements is documented in
_doc/taskmark_spec.md_.

Unless a path is given, *tm* operates on the _.tasks_ directory relative to
the current working directory (the layout described by the spec).

# COMMANDS
*init* [--orphan [_BRANCH_]] [--tasks-dir _DIR_]
	Bootstrap _.tasks_ with starter _active.tm.md_, _future.tm.md_, and
	_completed.tm.md_ files. Never overwrites a file that already exists.
	With *--orphan*, keeps the tasks directory on its own git branch,
	mounted as a worktree (see *--orphan*).

*sync* [-m _MSG_] [--tasks-dir _DIR_] [-p|--push]
	Stage and commit every change in the tasks directory (default message
	"tasks: sync (<timestamp>)"), and with *--push* push it. The tasks
	directory must be the top level of its own git work tree -- normally
	the worktree made by *init --orphan* -- so nothing outside it can be
	staged; a plain directory inside a larger repository is refused. Git
	hooks run as for any commit, and git's own messages are shown when a
	commit or push fails.

*list* [--pending|--all] [--claimed|--unclaimed] [--not _TAG_]... [_TAG_...] [--tasks-dir _DIR_] [_file_...]
	Print one line per task, its handle and summary, e.g.
	"[k7q2x] (A) Task text id:k7q2x", without payload blocks, to keep
	listings short for humans and AI agents alike. A pending task carrying
	a `Claimed` field has ` (claimed: VALUE)` appended. By default, lists
	pending tasks from the active task document. With *--all*, lists both
	pending and completed tasks, each with its checkbox after the handle
	(`[ ]` pending, `[x]` completed). *--claimed* and *--unclaimed* narrow
	the listing to pending tasks with or without a `Claimed` field. An
	argument starting with '+' or '@' is a tag: only tasks carrying every
	_TAG_ given, as a whole word anywhere on the task line, are listed, and
	*--not* _TAG_ leaves out tasks carrying it. Given several files, each
	listing is headed `== <file>`. A file with nothing to list prints
	nothing on standard output and a short note on standard error. A
	missing file is an error.

*tree* [--pending|--all] [--ascii] [--why _ID_] [--not _TAG_]... [_TAG_...] [--tasks-dir _DIR_] [_file_...]
	Display a top-down dependency forest (blocker to unblocked) for the
	active task document or the given files, showing handles without
	brackets. Each root is an independent chain of work. Ready tasks are
	marked `(ready)`, claimed tasks `(claimed: VALUE)`, tasks that
	conflict with a claimed one `(conflicts: id:ID)`, and completed tasks
	(with *--all*) `[x]`. Diamond dependencies expand once and
	show `(also needs: ...)` on the first branch and `(see above)` on later
	ones; blockers outside the displayed set (in other files or excluded
	by filters) or unknown identifiers are noted inline, with pending
	blockers in _future.tm.md_ tagged `[future]` and summarized at the
	bottom by how many pending tasks are transitively blocked behind them.
	With *--why*, print the provenance (line number and whether from a
	continuation line) of each dependency of _ID_, which is looked up in
	the given files and then in every task file. Accepts the same
	tag filters and file arguments as *list*.

*next* [--all | --claim [--as _NAME_]] [--not _TAG_]... [_TAG_...] [--file _FILE_] [--tasks-dir _DIR_]
	Print the task to start, in the format of *list*: among the unclaimed
	pending tasks of _active.tm.md_ (or *--file*) that match the tag
	filters and have no unmet dependency, the one with the highest priority
	flag, or the first in file order when none is flagged. A task that
	conflicts with a claimed one (see TASK IDENTIFIERS) is passed over, and
	the reason goes to standard error. With *--all*,
	print every ready task, one line each, in that same order; cannot be
	combined with *--claim*. Two tasks listed by *--all* may conflict with
	each other: claiming one withdraws the other. A dependency (see
	TASK IDENTIFIERS) is met once the task it names is completed, in any
	task file. A dependency naming no task counts as unmet and is reported
	on standard error. With *--claim*, selects and stamps `Claimed` in one
	step under `.tm.lock`; without it, a reminder to claim the task before
	starting goes to standard error. When no task is ready, prints nothing on standard
	output, a note on standard error (naming how many are claimed when any
	were passed over, and each task waiting on one still pending in
	_future.tm.md_, which cannot complete until it is promoted), and
	exits 0.

*add* _<task-text>_ [-p|--priority _PRI_] [--section _SECTION_ | --before _TASK_ | --after _TASK_] [--file _FILE_] [--tasks-dir _DIR_]
	Add a pending task at the end of the named section's own content
	(before its first subheading), or of the first heading's when no
	*--section* is given; or, with *--before* or *--after*, directly above
	the named task or directly below its payload, under whatever heading
	that task sits. An unknown section or a missing file is an error;
	no file is ever created. *-p A* adds the `(A)` priority flag. The task
	is stamped with a new identifier (see TASK IDENTIFIERS) unless its text
	already carries one, such as one carried over from an existing
	numbering scheme (`tm add "Fix the parser id:z0114"`); a supplied
	identifier that already occurs in any task file is an error.

*search* [--all] [--not _TAG_]... [_TAG_...] [--tasks-dir _DIR_] [--] _<text>_ [_file_...]
	List the tasks whose task line or payload contains _text_, compared
	literally and without regard to case, in the format of *list* followed
	by the file and line of the task, and each matching payload line
	beneath it with its own file and line. Searches the pending tasks of
	_active.tm.md_ and _future.tm.md_, or of the files given; *--all* adds
	completed tasks (marked `[x]`) and, with no files given,
	_completed.tm.md_ and the archive. Tag filters apply as for *list*.
	Exits 1, with a note on standard error, when no task matches.

*id* [--tasks-dir _DIR_] [_file_...]
	Stamp a new identifier on every pending task that lacks one, in
	_active.tm.md_ and _future.tm.md_ or in the files given. Completed
	tasks are never changed. Also reports, on standard error, any
	identifier carried by more than one task in any task file.

*claim* _<hash-or-pattern>_ [--as _NAME_] [--force] [--file _FILE_] [--tasks-dir _DIR_]
	Find a pending task in _active.tm.md_ (or *--file*) by handle or
	substring and stamp a `Claimed` field (`> **Claimed:** YYYY-MM-DD [NAME]`)
	into the leading run of its labeled fields under `.tm.lock`. The
	claimant defaults to *$TM_CLAIMANT*, then the current Git branch of
	the working directory, or is omitted outside a Git repository. Refuses
	with exit status 1 if the task is already claimed unless *--force* is
	given, which replaces the field in place. Also refuses, unless
	*--force* is given, a task that conflicts with a claimed one.

*release* _<hash-or-pattern>_ [--as _NAME_] [--force] [--file _FILE_] [--tasks-dir _DIR_]
	Remove the `Claimed` field (and any blank line left directly beneath
	the task line by the removal) from a pending task in _active.tm.md_
	(or *--file*) under `.tm.lock`. Works out the caller's name as *claim*
	does and refuses with exit status 1 if another session holds the claim
	unless *--force* is given. A claim with no name recorded can be
	released by anyone. Because the name comes from *--as*, *$TM_CLAIMANT*,
	or the Git branch, two sessions on the same branch that name nothing
	look like one session. Exits 1 if the task is not claimed.

*done* _<hash-or-pattern>_ [--git [_REV_]] [--file _FILE_] [--tasks-dir _DIR_]
	Find a pending task in _active.tm.md_ (or *--file*) by handle or
	substring (see TASK HANDLES), mark it `- [x]` in place, remove
	its `Claimed` field if present, and stamp a Completed field with the local date into
	the leading run of its labeled fields, adding `git:<sha>` with *--git*.
	Only pending tasks are candidates; a match that is already completed is
	reported as such.

*move* _<hash-or-pattern>_ [--from _FILE_] [--to _FILE_] [--section _SECTION_ | --before _TASK_ | --after _TASK_] [--tasks-dir _DIR_]
	Move a task and its payload from one file to another (by default from
	_future.tm.md_ to _active.tm.md_), or to another place in the same
	file, placed as for *add*; with *--before* or *--after* in one file,
	this reorders the queue. The destination is written before the task
	is removed from the source, so an interrupted move leaves a duplicate,
	never a loss. The destination must exist.

*reorder* [--from _FILE_] [--to _FILE_] [--section _SECTION_ | --before _TASK_ | --after _TASK_] [--tasks-dir _DIR_] [--stdin | _<handle>_...]
	Atomically reorder or batch-move multiple tasks in the exact order
	given under `.tm.lock`. Both *--from* and *--to* default to the
	configured active file. With *--stdin*, reads handles one per line
	from standard input, ignoring blank lines. Placement follows *move*
	(*--before*, *--after*, or *--section*); when none is given, tasks are
	placed at the top of the file (or beneath its leading heading, stepping
	into the first subsection under a bare level-1 title and preserving any
	leading preamble prose). Full payloads and formatting are preserved.
	Refuses without modifying any file on an empty handle list, unknown,
	ambiguous, or duplicate handle, or if any resulting file fails
	*validate*. For cross-file moves the destination is written before the
	source.

*check-order* [--tasks-dir _DIR_] [_file_...]
	Check task file(s) (defaulting to the configured active file) for
	file-order inversions among pending tasks: a *dependency inversion*
	(a pending task appearing before a pending task in the same file that
	it depends on) or a *priority inversion* (a pending task with a higher
	priority flag appearing after a lower-priority or unprioritized
	pending task that is not a transitive dependency of it). Completed
	tasks are ignored. Prints one finding per inversion and a summary
	line; exits 0 when clean and 1 when inversions are found.

*tag* _<handle>_ [_+TAG_|_@TAG_]... [*--remove* _TAG_]... [--file _FILE_] [--tasks-dir _DIR_]
	Add or remove `+project` or `@context` tags on the task's own line
	under `.tm.lock`, refusing the write if the task would stop validating.
	Matches whole tokens outside inline code spans, leaving payloads and
	the checkbox, priority, and identifier untouched. New tags are placed
	before a trailing `id:<id>` token when present. Prints the resulting
	line; adding a tag already present or removing one that is absent
	changes nothing and notes it on standard error.

*payload* _<hash-or-pattern>_ [--append | --replace] [--file _FILE_] [--tasks-dir _DIR_]
	Print a task's payload on standard output, without its four-space
	indent. With *--append*, add standard input beneath the payload,
	separated by a blank line; with *--replace*, put standard input in the
	payload's place. The input is payload content without the indent, as
	*dedent* emits it, so a payload is edited with
	*tm payload k7q2x | sed ... | tm payload k7q2x --replace*. The task is looked for in _active.tm.md_,
	then _future.tm.md_ (or only in *--file*), pending or completed. The
	write is made under the lock (see FILES), so it cannot discard another
	session's change to the file, as editing the file directly can; prefer
	*--append*, which also cannot discard a change to the same payload.
	Nothing is written when the input is empty or the task would no longer
	pass *validate*.

*sweep*
	Move every `- [x]` task and its payload out of _active.tm.md_ and into
	_completed.tm.md_, directly beneath its title with no section headings,
	ordered newest first per sweep.
	Headings and top-level prose in _active.tm.md_ are never swept, even when
	every task beneath them is done. _future.tm.md_ is never read or written.

*archive* [--max-bytes _N_]
	Move individual tasks aged out of _completed.tm.md_ into
	_.tasks/archive/<YYYY>/<YYYY-MM>.tm.md_, grouped by the month of
	each task's *Completed* date and inserted newest first beneath the
	archive file's title. A task is retained if it is among the 2 newest
	or its *Completed* date is within the last 14 days, unless
	*--max-bytes* (or *archive_max_bytes*) is greater than 0 and
	_completed.tm.md_ exceeds that size, in which case the oldest dated
	tasks archive first while always keeping at least the newest task.

*check-shas* [--branch _REF_] [--tasks-dir _DIR_]
	Report each `git:<sha>` citation in any task file, the archive
	included, that does not name a commit in the repository holding the
	tasks directory, as _file_:_line_: git:_sha_ _reason_. With *--branch*,
	also report commits not reachable from _REF_, such as the commits of a
	feature branch that was squash-merged. Exits 1 when it reports
	anything.

*overview* [--pending|--all] [--claimed|--unclaimed] [--not _TAG_]... [_TAG_...] [--workspace _DIR_]
	Print the tasks of every repository in the workspace (see WORKSPACE),
	read live from each one's active file in the format of *list* and
	headed `== <repo> (<path>)`. Filters apply as for *list*.
	Repositories with nothing to list are named on standard error.

*check-refs* [--all] [--workspace _DIR_] [--tasks-dir _DIR_]
	Check every `<repo>:<id>` citation (see WORKSPACE) in the project's task
	files, the archive included, or with *--all* in those of every
	repository in the workspace. Reports each one whose _id_ no task of
	that repository carries, as _file_:_line_: _repo_:_id_ names no task,
	and exits 1 if there are any. Also reports, without affecting the exit
	status, pending tasks whose every citation names a completed task, as
	candidates to close, and unknown words made only of letters or only of
	digits, which may not be citations (`repo:latest`).

*remap* _OLD_ _NEW_ [_OLD_ _NEW_...] [--tasks-dir _DIR_]
	Replace every citation of commit _OLD_ -- any abbreviation of it, such
	as `git:a1b2c3d` for a full _OLD_ -- with `git:`_NEW_, in every task
	file, the archive and completed tasks included. Each _NEW_ must name a
	commit. Prints, per pair, how many citations changed in how many
	files, which can go in the message of the task commit that records the
	remapping.

*validate* [--fix] [--strict] [file...]
	Validate taskmark file(s) for SPEC-TASKMARK-07 compliance. If no _file_
	is given, defaults to the configured active file. If *--fix* is given,
	automatically repairs common formatting errors (over-indented bullet
	continuations and sub-lists, wrapped labeled fields, missing blank lines
	after labeled fields, prose directly beneath a task or payload, hard
	tabs, leading frontmatter blocks from pre-0.4 files, and top-level dash
	bullets converted to '\*'). The file's newline style is preserved. A
	task line indented one to three spaces is never promoted to a task,
	since it may be a sub-item: directly beneath a task (with no blank line)
	it becomes a bullet in that task's payload, and after a blank line or
	outside a task it is reported and left alone. If
	*--fix* cannot make a file conform, it leaves the file untouched, prints
	the file's original errors (so every line number matches the file on
	disk) followed by a line stating that *--fix* could not repair the file
	and wrote nothing, and exits 1. Exits 0 on success (or successful repair), 1 on validation
	failure or file error.

	Beyond the rules of the specification, prints non-fatal `[WARN]` lines
	that never change the exit status (unless *--strict* is given): a
	*Created*, *Due*, *Completed*, or *Claimed* field whose value is not
	the registered date format; a second *Claimed* field on one task;
	a `\*\*Key:\*\*` inside a field's value, which is read as text and is
	usually a second field written on the same line; a *Conflicts* field
	naming no `id:` identifier; a continuation line
	starting with a multi-word `\*\*Key name:\*\*` on a pending task,
	which is read as part of the field above it (beneath *Depends*, any
	identifier on it becomes a dependency); a pending task depending on one still pending in
	the configured future file, looked up in every task file even when
	only the active file is validated; and an identifier
	carried by two tasks
	among the files given. In a completed task only the *Completed* field
	is checked: the rest of its text is a record. Duplicate identifiers are
	looked for only among the files given; *id* checks every task file. Output is coloured only when standard output is
	a terminal and the *NO_COLOR* environment variable is unset or empty.

*indent* [info]
	Read stdin, prefix every non-blank line with the four-space payload
	indent, and write the result to stdout. Blank lines are emitted
	genuinely empty. _info_, if given, wraps the result in a fenced code
	block carrying that info string.

*dedent* [--fence]
	Read stdin, remove exactly four leading spaces from every non-blank
	line, and write the result to stdout. Exits non-zero rather than
	truncate a line that lacks the full four-space prefix. *--fence* also
	drops the first and last line, for lifting a fenced block back out.

*help*
	Show a short usage summary.

*version*
	Print the version and exit.

# OPTIONS
*--pending*
	With *list* and *tree*: output only pending tasks (the default).

*--all*
	With *list* and *tree*: output both pending and completed tasks. *list*
	marks each task with its checkbox (`[ ]` pending, `[x]` completed);
	*tree* marks completed tasks with `[x]` and omits `[ ]` on pending
	tasks.

*--ascii*
	With *tree*: use ASCII connectors (`|-- `, \``-- \`, `|   `) instead
	of Unicode box-drawing characters.

*--why* _ID_
	With *tree*: show where each dependency of _ID_ (identifier or handle)
	was read from, including line number and whether it came from a
	continuation line.

*--strict*
	With *validate*: exit 1 if any `[WARN]` line is emitted.

*--not* _TAG_
	With *list*, *tree*, and *next*: leave out tasks whose line carries
	_TAG_ (e.g. `--not @review`). May be repeated.

*-p*, *--priority* _PRI_
	With *add*: assign a priority flag `(A)`-`(Z)` to the task.

*--section* _SECTION_
	With *add*, *move*, and *reorder*: heading (matched case-insensitively)
	whose own content the task is appended to. Must exist.

*--file* _FILE_
	Target file to operate on. Defaults to the configured active file.

*--before* _TASK_, *--after* _TASK_
	With *add*, *move*, and *reorder*: place the task directly above _TASK_,
	or directly below _TASK_'s payload. _TASK_ is a handle or pattern,
	resolved in the destination file as for *done*. Not combined with
	*--section*.

*--branch* _REF_
	With *check-shas*: also report citations of commits not reachable
	from _REF_.

*--workspace* _DIR_
	With *overview* and *check-refs*: the workspace directory, overriding
	*workspace* in the global configuration.

*--from* _FILE_
	With *move*: source file to move the task from. Defaults to _future.tm.md_, or
	_active.tm.md_ when the task is not in _future.tm.md_ but is there.
	With *reorder*: source file (default: _active.tm.md_).

*--to* _FILE_
	With *move*: destination file to move the task to. Defaults to the file holding the
	*--before* or *--after* task when exactly one of _active.tm.md_ and
	_future.tm.md_ does, else _active.tm.md_.
	With *reorder*: destination file (default: _active.tm.md_).

*--stdin*
	With *reorder*: read task handles one per line from standard input,
	ignoring blank lines. Cannot be combined with positional handles.

*--git* [_REV_]
	With *done*: record the short SHA of _REV_ (default *HEAD*) in the
	Completed field, e.g. `> **Completed:** YYYY-MM-DD git:<sha>`. _REV_
	must name a commit in the current repository. The word after *--git* is
	taken as _REV_ only when the command would otherwise have two
	arguments, so `tm done --git abc1234 parser` and `tm done parser --git`
	both work; `--git=`_REV_ is always unambiguous.

*--as* _NAME_
	With *claim*, *next --claim*, and *release*: identify the caller as
	_NAME_ in the `Claimed` field (`> **Claimed:** YYYY-MM-DD NAME`), overriding
	*$TM_CLAIMANT* and the current Git branch.

*--claim*
	With *next*: select the next ready task and stamp its `Claimed` field
	in one step under `.tm.lock`.

*--force*
	With *claim*: replace an existing `Claimed` field in place instead of
	refusing, or claim a task that conflicts with a claimed one. With *release*: drop another session's claim.

*--max-bytes* _N_
	With *archive*: keep _completed.tm.md_ within _N_ bytes (`0` disables
	size-based aging), overriding *archive_max_bytes* in _.taskmarkrc_.

*--dry-run*
	Report what would move and change nothing. Applies to *sweep* and
	*archive*.

*--tasks-dir* _DIR_
	Directory holding the task files. Defaults to _./.tasks_, or the
	*tasks_dir* set in _.taskmarkrc_ (see CONFIGURATION).

*--orphan* [_BRANCH_]
	With *init*, run from the repository root: mount branch _BRANCH_
	(default _tasks_) at the tasks directory as a git worktree, add the
	directory to _.gitignore_ (and, when it is not _.tasks_, set *tasks_dir* in
	_.taskmarkrc_). An existing local branch is mounted as is; a branch
	already fetched from a remote is checked out tracking it, so a
	collaborator joins the shared
	task history; otherwise a new orphan branch is created with only the
	starter files, committed with hooks running. Works with any git that has
	*git worktree*. Refuses an existing directory that is not a worktree.
	The changed _.gitignore_ (and _.taskmarkrc_, if written) are left for you to
	commit.

*-m*, *--message* _MSG_
	With *sync*: commit message, passed to git verbatim.

*-p*, *--push*
	With *sync*: push after committing. The first push of a new branch sets
	its upstream to _origin_, or to the only remote.

*-h*, *--help*
	Show help for the command.

# TASK IDENTIFIERS
A task may carry an identifier: a word on its task line made of `id:` and
four or more lowercase letters and digits, e.g. `id:k7q2x`. It never
changes and is never reused, and it stays with the task when the task is
edited, moved, completed, swept, and archived, so it can be cited from
another task, a commit message, or a review note.

*add* and *id* assign identifiers. Each is five characters drawn at random
from _/dev/urandom_ (digits and lowercase letters without i, l, o, and u),
and is redrawn if it already occurs anywhere in _active.tm.md_,
_future.tm.md_, _completed.tm.md_, or the archive. There is no counter and
no index file. An identifier written by hand, or carried over from an
existing scheme (`Z-0114` as `id:z0114`), is equally valid.

A task names the tasks that must be completed before it can start in a
*Depends* field, which *next* reads:

```
- [ ] +api Add rate limiting id:k7q2x
    > **Depends:** id:m3x8a
```

Tasks that must not be in progress at the same time, such as two that rewrite
the same code, are kept apart by a *Conflicts* field on either of them:

```
- [ ] +api Rework the request parser id:p4t9c
    > **Conflicts:** id:k7q2x (both edit the parser)
```

While one of them is claimed, *next* passes over the other and *claim* refuses
it. In both fields only `id:` words are read; other text is for people.

Copying a task copies its identifier. *id* and *validate* warn when two
tasks carry the same one; give one of them a new identifier by hand.

# TASK HANDLES
*list* shows a _handle_ for each task, e.g. `[k7q2x]`. It is the task's
identifier when the task has one that no other task of the file shares.
Otherwise *tm* derives a deterministic 8-hex-digit hash from the task's
summary (the task line minus its checkbox and outer whitespace, so it
survives *tm done*) and shows its shortest prefix of at least 4 digits that
is unique within the file, e.g. `[f4a1]`. A hash handle is never written to
a file, and editing the task's text changes it.

*done* and *move* accept:
- An identifier, with or without its `id:` prefix.
- A hash handle, or any longer prefix of the same hash, with or without
  brackets. A prefix shared by several tasks is rejected, listing each
  candidate with its own unique handle.
- Otherwise, a case-insensitive substring of the task summary. A substring
  matching several tasks is likewise rejected with the candidates listed.

Two tasks with identical summaries share a hash; make their text differ to
address them separately.

For *add*, *done*, *move*, *list*, and *next*, `--` ends the options, so task text or
a pattern may begin with '-': `tm add -- "-v flag handling"`.

Task files may be symlinks: *tm* writes through a link to its target and
leaves the link in place.

# WORKSPACE
A workspace is a directory holding several Git repositories, at any depth,
each with its own task files. *overview* and *check-refs* find it from
*--workspace* or from the *workspace* key of the global configuration file
(an absolute path, or one starting with `~/`):

```
workspace: /path/to/workspace
```

The *workspace-skip* key of the same file lists directory names separated by
spaces:

```
workspace-skip: archive build
```

A directory below the workspace with one of these names, at any depth, is not
searched. The names are matched literally, not as patterns. There is no default;
_node\_modules_ is always skipped.

Both keys are ignored in _.taskmarkrc_, since a project should not name paths
outside itself. A repository goes by the name of its directory, and the
workspace directory itself counts when it is a repository with task files.

A task in another repository is cited as `<repo>:<id>`, e.g. `parser:k7q2x`,
on a task line or in a payload. This is a convention of *check-refs*, not part
of the specification: *next* never waits on such a citation. Only the names of
repositories found in the workspace are recognized, so a citation of a missing
or misspelled repository is not reported; the summary line says how many
repositories were found. When two repositories share a name, a citation is
looked up in both.

# FILES
_.tasks/active.tm.md_
	The current sprint.

_.tasks/future.tm.md_
	Planned work not yet scheduled to a sprint.

_.tasks/completed.tm.md_
	Reverse-chronological archive of completed work, newest first per sweep.

_.tasks/archive/<YYYY>/<YYYY-MM>.tm.md_
	Tasks aged out of _completed.tm.md_, newest first. Tool-managed;
	never hand-authored.

_<tasks-dir>/.tm.lock_
	Transient lock directory held by *add*, *id*, *tag*, *claim*, *release*, *next --claim*, *done*, *move*, *reorder*, *payload*, *remap*, *sweep*,
	*archive*, and *validate --fix* for the duration of their read-modify-write,
	so concurrent *tm* runs wait for each other instead of losing updates.
	A stale lock left by a killed process may be removed by hand.

# CONFIGURATION
Configuration uses a flat `key: value` format, read from two locations, each
optional:

- *Global* — _\$XDG_CONFIG_HOME/taskmark/config_, falling back to
  _~/.config/taskmark/config_ when unset.
- *Local* — _.taskmarkrc_ in the current working directory or discovered
  by searching upward to the enclosing repository root. In a linked worktree
  nested in its own repository, a relative _tasks_dir_ that does not exist
  in the worktree is taken from the main checkout.

```
tasks_dir: .tasks
active_file: active.tm.md
future_file: future.tm.md
completed_file: completed.tm.md
archive_dir: archive
archive_max_bytes: 0
```

Resolution is per key, highest priority first: an explicit command-line
option, the local file, the global file, then the built-in default shown
above. When discovered in an ancestor directory, relative paths in
_.taskmarkrc_ are resolved relative to the directory containing it.
When *tasks_dir* is not set anywhere and _./.tasks_ does not
exist but _./doc/tasks_ (the pre-0.4 default) does, _./doc/tasks_ is used.
An absent file, an absent key, or an unparseable line falls back
silently to the next source. See _doc/taskmark_spec.md_ §9 for the full
resolution order.

# SEE ALSO
_doc/taskmark_spec.md_
	The SPEC-TASKMARK-07 specification implemented by this tool.
