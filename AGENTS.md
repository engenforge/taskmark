# Agent instructions

Guidance for any AI agent working on Taskmark. Read this before changing the specification, implementation, documentation, or test suite.

If a `CONTEXT.md` exists in a parent directory of this checkout (the maintainer's workspace
defaults), read it too; this file stands alone and wins where they differ.

## Commands

- Run full test suite: `make test` (or `make check`)
- Run individual test runners:
  - Line-scanner unit tests: `lua tests/tmscan_test.lua`
  - Config reader unit tests: `lua tests/tmmeta_test.lua`
  - Validator tests: `lua tests/test_runner.lua src/tmval.lua tests/fixtures`
  - Validator warning, message, and colour tests: `lua tests/tmval_test.lua`
  - Identifier and dependency tests: `lua tests/tmid_test.lua`
  - Sweep/archive tests: `lua tests/tmsweep_test.lua`
  - Init tests: `lua tests/tminit_test.lua`
  - Sync tests: `lua tests/tmsync_test.lua`
  - Release tooling tests: `lua tests/release_test.lua`
  - Mutation tests (list/next/add/id/done/move): `lua tests/tmmutate_test.lua`
  - Citation tests (check-shas/remap): `lua tests/tmsha_test.lua`
  - Workspace tests (overview/check-refs): `lua tests/tmworkspace_test.lua`
  - Config resolution tests: `lua tests/tmconfig_test.lua`
  - Filter tests: `lua tests/tmfilter_test.lua`
  - I/O filesystem unit tests: `lua tests/tmio_test.lua`
  - CommonMark conformance oracle: `lua tests/commonmark_test.lua` (requires `make build/cmark.so`)
- Check man page matches scdoc source: `make man-check`
- Regenerate man page from scdoc source: `make man` (requires `scdoc >= 1.11.5`)
- Reproducible source tarball in `build/dist/`: `make dist`
- Reproducible installed-image tarball in `build/dist/`: `make dist-bin`
- Prepare a release (maintainer only; never without being asked): `make pre-release VERSION=X.Y.Z` -- bumps `VERSION` and dates the changelog; the maintainer reviews, commits, and tags

## Boundaries

- **Always:** start any test suite that runs git with `require("testgit").isolate()` (see `tests/testgit.lua`), so it never uses the developer's git configuration (a signing key would prompt for its PIN). `make test` fails a suite that runs git without it.

## Task tracking

This project tracks its own work with Taskmark in `.tasks/`, a worktree of the orphan `tasks`
branch that is ignored on `main` (repository-wide searches skip it). In a fresh clone, run
`tm init --orphan` to mount `origin/tasks` there.

## Sources of truth

1. **`doc/taskmark_spec.md`** is the normative authority for the SPEC-TASKMARK-07 specification.
2. The validator (`src/tmval.lua`) and line scanner (`src/tmscan.lua`) must enforce what the specification defines.
3. Informative documents (`README.md`, `doc/tm.1.scd`, etc.) follow the specification.

## External Path Exceptions

- `~/tasks/`
- `~/tasks`

## Repository notes

- `make dist` and `make dist-bin` build only from the committed `HEAD`; uncommitted and untracked files are never included, so commit first. Each removes earlier commits' artifacts from `build/dist/` before building.
