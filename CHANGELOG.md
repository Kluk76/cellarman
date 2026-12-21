# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project aims
to follow [Semantic Versioning](https://semver.org/) from 0.2.0 on.

## [0.5.9] - 2026-12-21

The example lot's single fix round is now bound to the CRITERION of the plan, not to severity alone, and an
incomplete verification can no longer end 'ready'. `PROTOCOL.md` and the kernel do not change. To adopt:
copy the new `skeleton/workflow-lot.example.js`.

### Changed

- `skeleton/workflow-lot.example.js`: the fix round now runs for a blocking finding (tests/ included) OR a
  PROMOTED should-fix. The promotion is decided in JS (`promoted()`), never on the verifier's word: the
  finding carries `plan_ref`, either `C<n>` (written in the plan, word boundary, upper-cased, on a staged
  file or under tests/) or `trace` (kind `lecture`, claim about a message / trace / audit / journal / log,
  on a staged code file that is not .md or .css). A `decision` is never promoted. A promoted finding that
  is not fixed or not confirmed leaves the verdict 'needs_fixes'. The verifiers and the synthesis agent
  both carry `plan_ref` in their schema and instructions; `rel()` also strips the absolute worktree prefix.

### Fixed

- `skeleton/workflow-lot.example.js`: a verifier that died (fewer reports than expected) could still end in
  'ready' when the synthesis held nothing to fix. An incomplete verification is now ALWAYS 'needs_fixes',
  even when the fix round succeeded.

## [0.5.8] - 2026-12-16

The example lot no longer runs any full suite of a test that embeds its own mutants: it returns the list
of those it touched, to be played outside the lot. No kernel change. To adopt: take the changes of
`skeleton/workflow-lot.example.js` into your own `lot.js`, and give yourself a queue for the full suites.

### Changed

- `skeleton/workflow-lot.example.js`: every step stays in fast mode (real code, plus the mutants the lot
  touches). The mutation verifier and the re-check no longer run a full suite. The result carries
  `full_suite_queue` (embedding tests touched, without duplicates), and `recheck.full_suite_green` becomes
  `recheck.no_regression` (the lot's tests in fast mode, compared with origin/main).
- `profiles/example.conf`: `PF_LOT_FULLSUITE_ALLOWED_LABELS` may be emptied when no lot runs a full suite.

### Added

- `pm-kit/LESSONS.md`, L39 "Full suites leave the lot": the measurement, the queue (before a deploy and at
  night), the guard needed in every language of the test base, and the bare `PATH` of a night service.
  L24 and the risk levels of L33 point to it.

## [0.5.7] - 2026-12-15

The pre-flight reports where its time goes, the lot watcher stops raising false STUCK alerts on work
done by child processes and no longer leaves CPU loops behind, and the kit gains a two-kilobyte state
script that needs no PM consult. To adopt: copy `pm-kit/kernel/pm-preflight.sh`,
`pm-kit/kernel/lot-watch.sh`, `pm-kit/PROTOCOL.md` (and paste the kernel into your agent file again)
and the new `pm-kit/etat-court.sh`; the new profile keys are optional.

The compliance harness follows the kernel: a `consult: question` no longer runs the pre-flight, so
`tests/comply/spec.tsv` grades the pre-flight steps on plans only and asks a question to read the
index whole and say « pre-flight: not run (question) » (new steps `index_read_question` and
`preflight_skip_stated`, kernel hash re-baselined, fixture and question scenarios updated, self-test
cases G5).

### Added

- `pm-kit/etat-court.sh`: the build state in about 2 KB without the PM. Live claims (last row per slug is
  open or restated), youngest first, age recomputed at each call, "verify still alive" past
  `PF_CLAIM_STALE_DAYS`; optionally the plan items carrying a marker. Reads the sources at each call and
  writes nothing, so it cannot go stale. Exit 0, 3 (a declared source is missing, named) or 64.
  `--self-test` runs in `tests/smoke.sh`. Profile keys, all optional: `PF_STATE_PLAN_FILE` (empty = no
  plan block) and `PF_STATE_INPROGRESS_MARKER` (default `IN PROGRESS`); it also reads `PF_CLAIMS_FILE` and
  `PF_CLAIM_STALE_DAYS`.
- `pm-kit/kernel/pm-preflight.sh`: every section is timed. The text output ends with a `timing:` line
  (the five slowest sections or sub-calls), `--json` carries the full `timing` array, and
  `PF_PREFLIGHT_TIMING_LOG` (empty, the default, = off) appends one TSV line per section and per pass
  (epoch, short HEAD, section, seconds) to find the worst case over time. Works with bash 3.2 (no
  `EPOCHREALTIME`).

### Changed

- `pm-kit/PROTOCOL.md`: a `consult: question` skips Step 0 and answers « pre-flight: not run (question) »;
  a consult for a plan, a review or a report-back still cannot waive it. The Response section names the
  two moments a PM is consulted: the plan before a high-risk change, the report-back at the end.
- `pm-kit/kernel/pm-preflight.sh`: a bare `_dirty_paths` (the touched population) no longer lists
  untracked files (`--untracked-files=no`): hundreds of untracked data or capture files in a shared tree
  inflated every check. A file named by `--paths` still enters, and a call scoped by a pathspec (P3, the
  migrations directory) still sees untracked files, so a new untracked migration stays visible.

### Fixed

- `pm-kit/kernel/lot-watch.sh`: the CPU of a DESCENDANT of a process of the run now counts (a database
  server or an interpreter that changed its working directory and environment). A run whose only
  computing process was such a child was reported STUCK.
- `pm-kit/kernel/lot-watch.sh --self-test`: it left endless CPU loops behind when interrupted (two cores
  at 100 % for 80 minutes on the origin project). The loops are bounded, the helper is launched directly
  (no list subshell, so `$!` is the real parent), and the cleanup kills the children as well.

## [0.5.6] - 2026-12-15

A script stopped by `timeout` now really stops. `PROTOCOL.md` did not change. To adopt: copy the
files listed below; in your own scripts, replace `trap '<cleanup>' EXIT INT TERM` with the form
given in `pm-kit/LESSONS.md` L36.

### Fixed

- `trap '<cleanup>' EXIT INT TERM` ran the cleanup on SIGTERM and then RESUMED the script, so
  `timeout N pm-preflight.sh` never stopped it (measured: 786 s under `timeout 500`). An agent's shell
  tool then moved the command to the background and the agent stayed « waiting on a shell ». Cleanup
  stays on EXIT; TERM and INT now exit 143 / 130, which fires EXIT. Fixed in
  `pm-kit/kernel/{pm-preflight,graph,host-sweep,lot-watch,rails-index}.sh`, `pm-kit/init.sh`,
  `pm-kit/lint-claims-session.sh`, `pm-kit/profiles/extractors/{php-include,sql-table}-edges.sh` and
  `tests/conf-surface.sh`.

## [0.5.5] - 2026-12-15

The pre-flight is several times faster with identical verdicts, and the example lot workflow no
longer starts its fix round for findings that are not blocking. `PROTOCOL.md` did not change. To
adopt: copy `pm-kit/kernel/ownership-lint.sh` and `pm-kit/kernel/pm-preflight.sh`; if you use the
example workflow, copy `skeleton/workflow-lot.example.js` again (and adjust the `tests/` pattern in
`isCodeBlocker`); the new profile keys are optional; see `pm-kit/LESSONS.md` L31 to L35.

### Added

- `pm-kit/kernel/pm-preflight.sh`: profile probes (section P11, `PF_PREFLIGHT_PROBES`). A project declares
  `name|command` lines for checks the kernel cannot know about, such as a schema snapshot that has gone
  stale; exit 0 is ok, 3 or a timeout is UNMEASURED, anything else a WARN carrying the first output line.
  A probe never stops the sequencing; a malformed line is reported, never skipped.

- `pm-kit/kernel/pm-preflight.sh`: `PF_DOCTOR_TTL_MIN` (a memory-doctor run with no FAIL is reused
  for that many minutes, and its age is printed; 0, the default, runs the doctor every time) and
  `PF_CACHE_DIR` (where the caches live; default `${XDG_CACHE_HOME:-~/.cache}/pm-kit`).
- `skeleton/workflow-lot.example.js`: a shared severity definition for the verifiers, and a
  `to_triage` list in the light result for the findings that are not blocking.
- `profiles/example.conf`: the two keys above.
- `pm-kit/LESSONS.md` L31 to L35: measure before blaming the machine; the fix round starts only on a
  blocking defect in the code; verify by risk, not by size; a test whose schema was typed by hand is
  green and wrong; every deploy ends with a smoke and "deployed but red" has its own exit code.

### Changed

- `pm-kit/kernel/ownership-lint.sh`: the ownership map is parsed once into arrays instead of being
  re-read for every path (112 s of CPU per pre-flight on a 3,500-line map on the origin project).
  Output is byte-identical.
- `pm-kit/kernel/pm-preflight.sh`: a GREEN agent-guard self-test is remembered by content (guard,
  its cases file, bash and jq versions); any change plays it again, and a red or untested result is
  never cached. On the origin project the pre-flight went from 99 s to 8 s.
- `skeleton/workflow-lot.example.js`: the fix round runs only when a confirmed finding is blocking
  and touches something other than `tests/` (it ran in 97 % of the origin project's lots, 99 of
  them with no blocking defect). A blocking finding limited to tests leaves the verdict
  `needs_fixes` and starts nothing; the verdict becomes `ready` for non-blocking findings only if
  every verifier answered and the build gates are green.

## [0.5.4] - 2026-12-13

The orphan sweep no longer kills a live, detached job, and `lot-watch.sh` raises fewer false alarms and
can report free slots and a run summary. `PROTOCOL.md` did not change. To adopt: copy the new
`pm-kit/kernel/host-sweep.sh` and `pm-kit/kernel/lot-watch.sh`; the new profile keys are optional;
see `pm-kit/LESSONS.md` L30.

### Added

- `pm-kit/kernel/host-sweep.sh`: `PF_HOST_PROC_SPARE_RE` (a matching process that bounds itself with
  `--timeout <s>` is spared, with its descendants, until that timeout plus
  `PF_HOST_PROC_SPARE_GRACE_S`, default 120 s) and `PF_HOST_PROC_GUARDED_RE` / `PF_HOST_PROC_GUARD_RE`
  (spared while its idle watcher lives). Spared rows show as `spared` in the listing.
- `pm-kit/kernel/lot-watch.sh`: `--slots` (instant count of active runs against `PF_LOT_MAX_ACTIVE`;
  exit 0 a slot is free, 4 full, 3 not measured) and `--run <id> --bilan` (per-agent durations, then
  `PF_LOT_BILAN_CMD <runId>`; also printed for every tracked run at the end of `--wait`).
- `profiles/example.conf`: the new keys above, and `PF_LOT_BILAN_CMD`.

### Fixed

- `pm-kit/kernel/host-sweep.sh`: a detached job launcher is adopted by init, so the sweep took it for
  an orphan and killed a test suite that was still running 43 minutes in.
- `pm-kit/kernel/lot-watch.sh`: after a cut the harness relaunches the same call (same `key`) under
  a new agent id and never writes a result for the old one, which then fired SILENT and LONG until
  the end of the run; the replaced agent no longer counts (an old agent that still writes after the
  new one started is still judged). STUCK is no longer raised for an agent that returned its result
  during the CPU sample.
- Self-tests: 6 new cases in `host-sweep.sh`, 13 in `lot-watch.sh`; removing a fix turns its case red.

## [0.5.3] - 2026-12-12

Having a parallel launcher for embedded mutants is not enough: say it in every prompt, and refuse
the serial loop at commit time. `PROTOCOL.md` and the kernel did not change. To adopt: if you use
the example workflow, copy the new `skeleton/workflow-lot.example.js`; consider the gate described
in `pm-kit/LESSONS.md` L27.

### Changed

- `pm-kit/LESSONS.md` L27: a gate must refuse a test that plays its embedded mutants one by one.
- `skeleton/workflow-lot.example.js`: the test budget injected in the build, verify, fix and
  re-check prompts now requires the shared parallel launcher.

## [0.5.2] - 2026-12-11

`lot-watch.sh` now watches a resumed run. `PROTOCOL.md` did not change. To adopt: copy the new
`pm-kit/kernel/lot-watch.sh`.

### Fixed

- `pm-kit/kernel/lot-watch.sh`: a run resumed with `resumeFromRunId` keeps its runId, and the harness
  writes `workflows/<runId>.json` only when a run ends, so during the whole resume that file still
  carries the first attempt's terminal state. `--wait` read it 3 s after a relaunch and exited
  "finished, no alert" while the resume ran for an hour unwatched. A journal newer than the end
  file (2 s tolerance) now marks the run active (RESUMED line in the report; it can be ABANDONED
  like a run without an end file). The journal alone is compared: an agent transcript is sometimes
  flushed 3-4 s after the end file (3 finished runs out of 482 measured). `--wait` also measures
  once more after `--every` when the run looks finished on its first measure. Self-test: 6 new
  cases; removing either fix turns them red.

## [0.5.1] - 2026-12-11

The lot workflow gets a watcher that outlives its session, a lighter and typed result, and a test
budget that is enforced instead of requested. `PROTOCOL.md` did not change. To adopt: copy the new
`pm-kit/kernel/lot-watch.sh` (Linux only; python3 and `/proc` are required, macOS exits 3
"not measured"); optionally set the `PF_LOT_*` keys documented in `profiles/example.conf` (all
off or defaulted until you do); if you use the example workflow, copy the new
`skeleton/workflow-lot.example.js` over yours and set its three ADJUST constants (the test
wrapper, the tests directory, the linters); read L26 to L29 if your agents run lots in the
background.

### Added

- `pm-kit/kernel/lot-watch.sh`: watches Claude Code Workflow runs and reports lots that go wrong
  as alerts that start with `ALERT`: SILENT (idle transcript and no process), LONG
  (agent active too long), FULLSUITE (a test embedding its mutants running in a guarded phase
  without child mode), STUCK (a wait with no result and no CPU between two snapshots, or a stale
  heartbeat), TOOMANY (too many active lots), plus the information line ABANDONED (dead session,
  never an alert). `--run <id> --wait` follows one lot and exits 0 or 4 when it ends;
  `--watch-all` is one pass for a timer, with alert and done hooks (`PF_LOT_ALERT_CMD`,
  `PF_LOT_DONE_CMD`) and a dead-man `last-pass`; `--summary`; `--self-test` (a fake session tree
  and real `sleep` processes, one polarity case per signal). It reads the profile through
  `profile-lib.sh` like the other kernel scripts, and works without one. Linux only.
- `profiles/example.conf`: the `PF_LOT_*` keys, each with its default and one comment line;
  `tests/conf-surface.sh` reads `lot-watch.sh`.
- `pm-kit/LESSONS.md`, L26 to L29: a watcher that dies with its session (timer, sweep, detached
  locked copy), parallel mutants under flock tokens (25 min to 6.6 min, 535 s to 140 s), one
  scratchpad folder per run, and judging the real test process rather than its wrapper.
- `tests/smoke.sh`, case LOTW: runs the `lot-watch.sh --self-test` (skipped, with a visible SKIP,
  on macOS or without python3).

### Changed

- `skeleton/workflow-lot.example.js`: the `graph` agent is removed (the second reviewer now
  runs for every non-solo decision); `args.decision` skips the triage agent; the result is
  light (under 4k characters, the detail stays in the run journal); findings are typed
  (`kind` = mutation | lecture | decision) and the verdict is judged on the kind of the
  confirmed finding; the fix agent may edit the test files a confirmed finding names; the test
  budget now requires a test wrapper (`LOT_RUN_ID`, timeout, heartbeat, cache) and reserves
  `BENCH_FULL_SUITE=1` for the mutation verifier and the re-check; verifiers no longer run the
  pre-commit hook; agent labels are `build:`, `fix:` and `recheck:` so that `lot-watch.sh`
  can tell the re-check, which may run the full suite once, from the fixer.
- `profiles/example.conf`: `PF_GRAPH_HOT_RANK_N` is no longer read by the example workflow; the key
  stays for an orchestrator that chooses `args.decision` from `graph.sh rank`.
- `README.md`: the kernel table lists `lot-watch.sh`; the section on the workflow example no longer
  describes a graph agent.

## [0.5.0] - 2026-12-11

Memory hygiene becomes automatic, and the doctor stops hiding how many files are over the cap.
`PROTOCOL.md` changed: the kernel has a new paragraph and the bindings table two new rows. To
adopt: re-paste the kernel block into your agent file, add the rows `${TOPIC_CAP}` (equal to
`PM_TOPIC_WARN`) and `${TOPIC_SPLIT_AT}` (about 70 KB) to its bindings table, and re-copy
`doctor.sh`. Doctor check 13 reports the missing rows or the stale kernel until you do.

### Added

- `pm-kit/PROTOCOL.md`, kernel, Memory: "Memory hygiene is yours, and automatic". Split on write
  past `${TOPIC_SPLIT_AT}`; catch-up in the same consultation when the doctor reports a file over
  `${TOPIC_CAP}`; the first line of the reply is `MEMORY HYGIENE DUE: ...` only when a split could
  not be done. New bindings rows `${TOPIC_CAP}` and `${TOPIC_SPLIT_AT}` (also in
  `skeleton/agent-example.md`).
- `pm-kit/LESSONS.md`, L25: the measured symptom (55 files over the cap, a list cut to ten).
- `tests/smoke.sh`, case H6: 13 oversized files give the true total, one `MEMORY HYGIENE DUE` line
  and `... and 3 more`; the clean case gives none.

### Changed

- `pm-kit/doctor.sh`, check 6: no more silent `head -10`. It prints the total, the ten largest and
  `... and N more`, and one summary WARN line, `MEMORY HYGIENE DUE: N topic file(s) over X KB
  (largest ...)`. The list is built in a temp file outside any pipe.

## [0.4.6] - 2026-12-10

A test budget for the lot workflow: a test that embeds its own mutants runs in full once, on the
final code. `PROTOCOL.md` did not change. To adopt: if you use the example workflow, copy the
`BUDGET` constant and its four injections from `skeleton/workflow-lot.example.js` into your
`.claude/workflows/lot.js`; read L24 if your tests embed mutants.

### Added

- `pm-kit/LESSONS.md`, L24 "Run a mutation-embedding full suite once, on the final code": fast
  mode by default (child mode plus the mutants the lot touches, plus a grep that every existing
  needle is still present), the full suite once on the final code (verifier, then the re-check
  only after a fix round, 2 at most), detached, never twice on an unchanged tree. Measured on the
  origin project: 5 full suites for a lot of 134 changed lines, 3.5 hours.

### Changed

- `skeleton/workflow-lot.example.js`: a `BUDGET` text injected in the builder, mutation-verifier,
  fix and re-check prompts. The builder and the fix agent never run the full suite; the verifier
  runs it once; the re-check runs it once on the final code. Decision logic and schemas unchanged.

## [0.4.5] - 2026-12-08

A lesson on test processes that outlive their test, and the means to measure them. `PROTOCOL.md`
did not change. To adopt: copy `pm-kit/kernel/pm-preflight.sh` and the new
`pm-kit/kernel/host-sweep.sh` over yours, then set the optional `PF_HOST_*` keys documented in
`profiles/example.conf` in your own profile (all off until you do); read L23 if your agents run
test servers or mutation benches on a developer machine.

### Added

- `pm-kit/LESSONS.md`, L23 "Test processes outlive the test that started them": test servers
  whose workers survive the master, idle shared test services, capped parallelism for
  mutation runs, an end-of-lot process sweep, and the `pkill -f` self-match trap. Measured on
  the origin project: about 650 orphaned test-server processes on an 8 GB laptop.
- Pre-flight section "P10 · host" (`pm-kit/kernel/pm-preflight.sh`): one line per check, WARN only
  and never STOP, `UNMEASURED` when the measure is missing (no `/proc/meminfo` or `timeout(1)`,
  a `du` that does not finish in 10 s), nothing printed when no key is set. Optional profile keys:
  `PF_HOST_PROC_PATTERNS`, `PF_HOST_PROC_MAX_AGE_H` (2), `PF_HOST_MEM_MIN_MB`,
  `PF_HOST_SCRATCH_DIRS`, `PF_HOST_SCRATCH_MAX_GB` (20), `PF_HOST_DISK_MIN_GB`,
  `PF_HOST_DISK_PATHS` (`/`), `PF_HOST_IDLE_CMD`. The pre-flight kills nothing.
- `pm-kit/kernel/host-sweep.sh`: dry run by default (PID, age, RSS, PPID, orphan or not);
  `--apply` kills by PID, TERM then KILL after 5 s, only the orphans older than the age limit;
  never `pkill -f`. `--self-test` here and on `pm-preflight.sh` (fake `sleep` processes, one
  orphan and one not, only the orphan dies). macOS: not tested.

## [0.4.4] - 2026-11-25

Sequencing now asks for small lots that can run side by side. To adopt: replace the kernel
block of your PM agent file with the new one from `pm-kit/PROTOCOL.md` (step 5 changed), and
re-copy the header comment of `skeleton/workflow-lot.example.js` if you use it.

### Changed

- `pm-kit/PROTOCOL.md`, step 5 (Sequencing): cut the work into lots small enough to build and
  verify in one short pass, give every lot the list of files it writes, so the orchestrator can
  run in parallel the lots whose lists do not overlap; name what parallel lots must not share
  (a file, a pending migration, a commit or release step). Speed comes from smaller lots run in
  parallel, never from a lighter verification. Measured on the source project: build time is
  agent reasoning, not test runtime, so a large lot is the slow part.
- `skeleton/workflow-lot.example.js`: a header note on parallel runs, and a measured hazard —
  messaging an agent of a run that is still going starts a second copy of it in the same
  worktree; change the plan by editing the plan file, or stop and relaunch.

## [0.4.3] - 2026-11-24

The fix round of the example workflow no longer trusts its own report. Nothing in the
kernel, the pre-flight or `PROTOCOL.md` changed. To adopt: re-copy
`skeleton/workflow-lot.example.js` over your `.claude/workflows/lot.js` if you use it.

### Changed

- `skeleton/workflow-lot.example.js`: the fix agent runs without isolation and edits the
  build worktree by absolute path, but its `staged` and `fixed` were self-reported. If its
  edits landed in the shared tree (it forgot the `cd`, or used a relative path), the
  report could still look clean.
  - The fix agent now also reports `tree_before` (`git write-tree`, right after the
    toplevel guard, before any edit) and `tree_after` (the same, after its last `git add`).
  - The re-check agent now MEASURES: `staged_measured` (`git diff --cached --name-only`
    in the worktree), `tree_measured` (`git write-tree`) and `wt_changed`
    (`tree_measured` differs from `tree_before`).
  - New pure function `fixIntegrity(fix, recheck, buildStaged)` returns a list of
    problems: a measured staged file outside the build, an index that moved after the fix
    agent reported, or fixes claimed while the worktree did not change (decided in code
    from `tree_measured === tree_before`, not from the agent's `wt_changed`). A non-empty list
    forces the final verdict to `needs_fixes` and is logged; the return value gains
    `fix_integrity`. Still one fix round, never a second.
  - The guard only proves that WT is a git repository root, not that it is the right
    one; `fixIntegrity` is what catches a wrong-but-valid repo.
- `tests/smoke.sh`: the VERSION assertion follows 0.4.3.

### Notes

- Checked: the pure functions were run on their cases (all OK, a stray staged file, a
  moved tree, fixes claimed with an unchanged worktree, no fix with an unchanged
  worktree), with a mutation of `fixIntegrity` that turns the check red, and the file
  passes `node --check` inside a wrapper. The script itself is still not run by the test
  suite.

## [0.4.2] - 2026-11-24

One bounded fix round in the example workflow. Nothing in the kernel, the pre-flight or
`PROTOCOL.md` changed. To adopt: re-copy `skeleton/workflow-lot.example.js` over your
`.claude/workflows/lot.js` if you use it.

### Changed

- `skeleton/workflow-lot.example.js`: motivation. On 136 runs of the source project's lot
  workflow, the mutation verifier found a blocking or should-fix defect in 98 % of runs,
  and the orchestrator was fixing them by hand, serially, after the fact.
  - The synthesis now returns structured data (`verdict` 'ready' | 'needs_fixes' |
    'reject', `confirmed` findings with the exact mutation in `evidence`, `refuted`,
    `missed_by_builder`, `report`).
  - New `Fix` phase: ONE Sonnet fix round in the same worktree (no new worktree, a hard
    guard that the git toplevel is the build worktree, only the build's staged files),
    then a targeted mutation re-check (each original mutation must now go red) plus the
    full test suite. Never a second round: what is left comes back as `needs_fixes`.
    Zero confirmed findings launches no fix agent. The workflow still stops before commit.
  - New pure functions `fixPlan(synthesis)` and `outsideStaged(after, before)`; the return
    value gains `fix`, `recheck` and `final_verdict`.
  - Orchestrator checklist: step 2 is residual fixes only; step 6 is the report-back to
    the PM agent in the background, after the deploy verification result has been read
    (or after the push if nothing is deployed), never during the deploy (it would record
    "pushed" instead of the state reached), without ending the session or committing the
    PM's files before its answer, then committing only the paths it names.
- `tests/smoke.sh`: the VERSION assertion follows 0.4.2.

### Notes

- Checked: the pure functions `reviewPlan`, `fixPlan` and `outsideStaged` were run by hand
  on their edge cases, and the file passes `node --check` inside a wrapper. The script
  itself is still not run by the test suite.

## [0.4.1] - 2026-11-22

An example workflow that uses the dependency graph, and one profile setting for it.
Nothing in the kernel, the pre-flight or `PROTOCOL.md` changed. To adopt: copy
`skeleton/workflow-lot.example.js` to `.claude/workflows/lot.js` if you want it, and add
`PF_GRAPH_HOT_RANK_N` to your profile.

### Added

- `skeleton/workflow-lot.example.js`, an opt-in example Claude Code Workflow script: a
  triage grid, a build in an isolated worktree that commits nothing, an always-on
  mutation verifier, a second reviewer when triage says so, when a file of the lot is
  hot in the graph, or when the graph measured nothing, and a synthesis that
  re-checks each finding and stops before commit. Its pure `reviewPlan(decision, graph)`
  was checked on the eight triage-by-graph cases; the script itself is not run by the
  test suite. `init.sh` does not install it (like `githooks-pre-commit.example`, it is
  an opt-in example).
- Profile variable `PF_GRAPH_HOT_RANK_N` (default 8, section 13 of
  `profiles/example.conf`): a file is hot when it is in the top N by in-degree of
  `graph.sh rank`. Read by the example workflow only, not by the kernel.
- README: "Using the graph to decide review depth".
- `tests/smoke.sh`: the VERSION assertion follows 0.4.1; `PF_GRAPH_HOT_RANK_N` sits in the agent-read block of the profile (no shell script reads it).

### Notes

- The source project also taught its own skills installer to prune files deleted
  upstream; the kit ships no skills installer, so there is nothing to port.

## [0.4.0] - 2026-11-21

A folded pre-flight, and a dependency graph with example extractors. Nothing in the
kernel prompt (`PROTOCOL.md`) changed, so its sha256 and the agent files' kernel block
are untouched. To adopt: copy `pm-kit/` over the installed one (`init.sh` does not
overwrite) and add the new section 12 of `profiles/example.conf` to your profile if you
want the graph; without it nothing changes except the folded output.

### Added

- **Pre-flight: ambient rails are folded (`--ambient-full` to unfold).** The rails keyed
  to the always-checked paths (`PF_ALWAYS_PATHS`) are printed as one `[ambient]`
  summary row per file (count per severity, plus the command that shows them in full)
  instead of one row each. Counters, the verdict line and the exit code are identical
  in both modes; a rail keyed to a `--paths` path stays verbatim; `--json` keeps
  every row. On the origin project: 127 KB to about 9 KB for the same run.
- **`pm-kit/kernel/graph.sh`, a deterministic dependency graph.** Edge file
  `state/artefact-edges.tsv` (`from`, `to`, `kind`, `provenance`, `source#line`;
  `EXTRACTED` / `INFERRED` / `AMBIGUOUS`, an unresolved edge is written `AMBIGUOUS`
  and never dropped). `build` runs the extractors the profile declares;
  `affected`, `summary`, `rank` and `path` query it. Exit 0 certain, 3 ambiguous, 4
  nothing, 2 not measured, 5 not a node, 64 usage. A query on an absent or stale edge
  file rebuilds it once (`--no-rebuild` refuses, `--allow-stale` answers from the old
  file); `--kind` takes a comma list. Idea credited to graphify, see the README.
- **Example extractors**, `pm-kit/profiles/extractors/php-include-edges.sh` and
  `sql-table-edges.sh`. Examples, not kernel: scanned files come from `PF_EDGE_INPUTS`
  and `--files-re`, the SQL one reads a plain text list of table and view names
  (`--tables`, required) and an optional `table<TAB>writer` file (`--writers`), and fails
  loudly when the list is missing or empty.
- **Pre-flight graph rows.** With `--paths`, one `ok` row per path that is a node of the
  edge file (the `graph.sh summary` line), capped by `PF_GRAPH_ROWS_MAX` (default 12).
  It never builds the graph and never warns; one `info` row when the edge file is absent
  or no extractor is declared; nothing without `--paths`.
- **Profile variables** `PF_EDGE_INPUTS`, `PF_EDGE_OUTPUT`, `PF_EDGE_EXTRACTORS`,
  `PF_EDGE_CMD_<name>`, `PF_GRAPH_ROWS_MAX` (new section 12 of `profiles/example.conf`;
  the agent-read block is now section 13). `init.sh` installs the profile with
  `PF_EDGE_INPUTS` and `PF_EDGE_EXTRACTORS` empty.
- `tests/graph-smoke.sh` (graph and extractors on fixture repositories, with
  `GSMOKE_MUTATE` switches), new `fold` and `graph-row` cases in `tests/smoke.sh`, and
  two cases in `tests/init.sh`; the workflow runs the graph suite on ubuntu, macOS and
  under mawk with `LC_ALL=C`.
- `pm-kit/LESSONS.md`: L21 (the pre-flight output is a fixed cost of every consult) and
  L22 (a skill body is injected whole on every load).

### Changed

- `tests/smoke.sh`: the ambient-warning cases assert on the row level (`^  STOP `)
  instead of the word STOP anywhere, since the fold row says "STOP-demoted-to-WARN".
  `tests/conf-surface.sh` counts `graph.sh` among the profile readers.

## [0.3.0] - 2026-10-06

Kernel Step 0 hardened, a compliance harness for the PM model, and a guard for the
agent's shell tool. Run `pm-kit/init.sh` on a new project, or for an installed one
re-instantiate the kernel (PROTOCOL.md, "Instantiating") and copy the new files by hand.

### Added

- **Kernel, Step 0 (protocol v3.1).** The pre-flight command writes to a fresh
  `mktemp` file and prints its name with the exit code; a consult cannot waive Steps
  0 to 2 (a request to skip them is named in the first line and the steps run anyway);
  and the output file must be "yours alone", never a fixed shared path such as
  `/tmp/pf.out`. The kernel block's sha256 changes
  (`39b91de2...` to `a2697975...`): the doctor reports an agent file carrying the old
  block as drift. `pm-kit/KERNEL-MIGRATION.md` has a "v3 -> v3.1" section; the v3
  table is untouched.
- **`tests/comply/`, the PM compliance harness.** `run.sh --repo <instance>` runs the
  PM agent on scripted consults in a sandbox copy of the instance's `HEAD` (a local bare
  `origin`, hooks disabled, `ssh`/`scp` stubbed) and grades its tool calls with literal
  detectors (pre-flight first, with the files, unpiped, to a private file; index read
  whole; rails and shipped lookups; verdict reported; no write; no remote). Paths come
  from the instance's `claude-brain/pm-kit.conf`, the agent name from the agent file's
  frontmatter. Scenarios are per instance; the shipped ones are written for the `acme`
  example. A real run costs API money and is manual only; CI runs only `selftest.sh`
  (52 offline cases against a fake `claude`).
- **Pre-flight `guards` check.** `PF_AGENT_GUARDS` (space-separated repo-relative paths,
  default `.claude/hooks/bash-guard.sh`) and `PF_AGENT_GUARD_SETTINGS` in the profile.
  For each guard it warns when the script is untracked, not named by any hook command
  in the settings file, or its `--self-test` is red (exit 3 = tested nothing); `jq`
  absent is UNMEASURED. Empty `PF_AGENT_GUARDS`: the check reports nothing. Note that it
  runs the guard's self-test on every pre-flight (about 10 to 20 seconds for the
  shipped guard on a slow machine).
- **`load-telemetry.sh` Skill leg.** Dispatches on `.tool_name`; a Skill-tool load
  appends `date<TAB>session8<TAB>skill` to `PM_SKILL_LOG` (new in `pm-kit.conf.example`
  and `skeleton/gitignore.example`) when the name matches `^[A-Za-z0-9._:@/-]{1,128}$`.
  The doctor's hook-wiring check now also reports a telemetry hook whose matcher lacks
  `Skill`, and lists `bash-guard.sh`.
- **`skeleton/hooks/bash-guard.sh` and `bash-guard.cases`.** A PreToolUse(Bash) guard
  with generic rules only: R1 (`--no-verify` / `-n` on git commit and push; `push -n` is
  a dry run), R1b and R1c (`core.hooksPath` against `BASH_GUARD_HOOKS_PATH`, default
  `.githooks`), R2 (`git add -A`, `--all`, bare `.`), R4 (an exit-code command in a
  non-last pipe stage, from `BASH_GUARD_EXITCODE_CMDS`), R5 (`&& echo` after such a
  pipeline). Fails open visibly, `--self-test` with exit 0 / 1 / 3. `init.sh` installs the
  script and its cases file, and `settings.example.json` wires it behind a `bash -n`
  wrapper. Some cases are adapted from affaan-m/ecc (MIT; notice kept in the file).

### Changed

- `skeleton/settings.example.json`: the telemetry matcher is `Read|Skill`, and a
  PreToolUse(Bash) block wires `bash-guard.sh`.
- The README quickstart's publish block names its paths instead of `git add -A`, which
  the installed guard refuses (R2).
- `pm-kit/init.sh` also copies `skeleton/hooks/*.cases`.
- `tests/smoke.sh` gives its sandbox projects an empty `PF_AGENT_GUARDS`, and adds cases
  for the guards check, the Skill leg and bash-guard (including the fail-open proof).

## [0.2.1] - 2026-10-02

Three small script fixes.

### Fixed

- **`rails-index.sh` read no severity behind the ruling badge.** A rail headed
  with the ruling badge (U+2696 U+FE0F), alone or after the new-rail badge, kept
  the badge in its prefix, so the severity marker after it was not seen at the
  head of the line and the rail was indexed as INFO. The badge is now stripped like
  the other one, so such a rail is indexed as WARN or STOP according to its
  marker. Rails that were wrongly indexed as INFO therefore become WARN or STOP:
  the pre-flight can report more warnings and blocking rails than before on an
  index that uses this badge.
- **`catalog.sh` harvested only the first line of a wrapped trigger.** The
  continuation `>` lines under a `> Trigger` line, which do not repeat the word,
  stayed out of the triggers column and out of `--grep`. The contiguous `>` run
  under a trigger line is now harvested (a bare `>` is skipped). It ends at the first
  line that is not a `>` line, after a line that ended its sentence with a final
  ".", and before a line that opens with a label (an emoji or bold), so a glued
  build-log or "ratified by" line is not read as trigger text.
- **`doctor.sh` checks 6 and 7 printed ok when `find` failed.** The topic-file
  size check and the archive retention check lost the exit status of `find` in a
  pipe, so a failing `find` looked like "nothing to report". `find` now writes to a
  temporary file outside any pipe, its exit status is read, and a failure prints a
  WARN line saying the check is UNMEASURED (with the exit code) instead of ok.

## [0.2.0] - 2026-10-02

The first release that installs and runs on a project that is not its origin.
It is the sum of four pieces of work: the audited script defects, the sync /
claims / scaffolding ports, protocol v3 with a rewritten README and optional
hooks, and an integration pass that made the scripts deliver what the new
protocol and README promise and proved the quickstart by running it.

### Behaviour changes

Read these before upgrading an existing install.

- **Exit code 3 means "did not run".** `pm-preflight.sh`, `ownership-lint.sh`,
  `rails-index.sh`, `lint-claims-session.sh` and `doctor.sh` (missing conf) exit 3
  when nothing was measured: no profile, a bad argument, a missing tool, an
  unusable repo root, and, for the lint, no ownership map or an unknown acting
  developer. Before, "no profile" was exit 2 (a STOP), usage errors were 64, the
  lint used 1 (the code of a shared lane) for "cannot judge", and the claims gate
  used 2. 0, 1 and 2 are verdicts; any other code means no verdict exists. The
  launcher passes every code through and exits 3 itself when the kernel is missing.
- **Open arbitration items past `PF_ARB_STOP_DAYS` are an ambient WARN**: marked
  `[ambient]`, with id, title, age and the threshold, counted in the verdict line
  and in `"ambient_warn"` of the `--json` summary, and never exit 2 by themselves. The
  register is checked on every run whatever the build is, so a hard STOP would freeze
  every unrelated build behind one stale item; whether an item is in this build's
  domain is the PM's call (kernel, Response item 9).
- **An always-checked (ambient) STOP is a WARN**, marked `[ambient]` in text and
  `"ambient":true` in `--json`. A STOP that comes from a governance path
  (`PF_ALWAYS_PATHS`) and not from the build's own paths no longer blocks unrelated
  work. Governance paths are passed to the lint as `--claim-exempt`: the lane check
  still applies, the claim check is waived.
- **`claim.sh` does not push unless asked** (`--push` or `PF_CLAIM_PUSH=1`), and
  even then it refuses when the branch carries other unpushed work. The pm-sync
  example no longer runs a bare `git push`: it pushes only when nothing but memory
  commits would go out.
- **Solo mode.** A repository with no remote, or whose `PF_REF_NAME` branch is not
  pushed, is one WARN ("single-clone mode"), not a permanent STOP; every comparison
  against the shared reference prints n/a. The doctor's "never fetched" warning is
  n/a with no remote.
- **`unmeasured` is a level.** A check whose target the profile declares but that
  could not be reached prints `UNMEASURED` (level `unmeasured` in `--json`, counted
  separately in the verdict line and in a new `"unmeasured"` field of the summary
  object) and keeps exit 1. A target the profile never declares prints n/a and
  changes nothing, so exit 0 (CLEAR) is reachable.
- **A claim's session field has one form**: `PF_SESSION_PREFIX` plus the first 8
  characters of the session id. `ownership-lint` recognises a hand-typed full id (or
  the 8 characters without the prefix) as the current session, and rejects any other
  malformed field by name, quoting the expected form; the pre-commit gate refuses an
  added live row that is not in that form.
- **The profile lost every variable no script read** (91 of them: queue, namespace,
  deploy, coupling, duplicate and fiscal sections, memory tiers, `DOMAIN_*`) and the
  6-field `PF_CLAIMS_FORMAT`. An old profile that still sets them keeps working
  (they are ignored); nothing to migrate. Renamed: the pre-flight check `mig-vps` is
  `queue-target`; the doctor's snapshot key `CLE-RESOLUTION-LIENS` is
  `LINK-RESOLUTION-KEY`; the fifth rails TSV column says `column:<col>` where it said
  `colonne:<col>`; the catalog no longer harvests "> Declencheur" trigger lines.
- **The doctor can FAIL on four new things** (so `doctor.sh --strict` can start
  failing on an existing install): a kernel token with no bindings row in the agent
  file, a leftover `PASTE-KERNEL-HERE` placeholder or no kernel block, a
  `${SESSION_PREFIX}` binding that differs from `PF_SESSION_PREFIX` (every claim
  would read as another session's), and `PM_INDEX` and `PF_PM_INDEX` naming
  different files. Kernel drift against
  `PROTOCOL.md` is a WARN.
- **The pre-flight can warn on two new things**: `memory-fresh` (N code commits since
  the last memory commit; `PF_MEMORY_COMMIT_WARN`, default 10, 0 = off) and
  `rails-stale` (the index is newer than the rails table).
- **The arbitration check reads the profile**: header pattern `PF_ARB_HEADER_RE`
  (default `^### `), id pattern `PF_ARB_ID_RE`, closure words `PF_ARB_CLOSED_RE`, an
  optional declared-age pattern `PF_ARB_DECLARED_AGE_RE`. The French "· N j" age
  field is no longer read, and the pre-flight carries no escalation wording at all:
  the line states id, title, age and threshold, and the policy lives in the agent
  file's `${ESCALATION_POLICY}` binding.
  The doctor's register check (section 12) follows `PF_ARB_FILE` instead of a
  hardcoded file name.
- **`PF_QUEUE_TARGET` is now used** as the command that lists the queue on the
  deploy target (with `--probe-db`); the pre-flight used to ignore it.
- Messages and comments in every script are English.

### Added

- **`PM_OFFLINE=1`.** An environment switch under which no kit script touches the network: `pm-preflight.sh` skips `git fetch`, the deploy-target leg and the schema probe and reports each UNMEASURED "offline (PM_OFFLINE=1)" (exit 1, never an ok); `pm-sync` and `claim.sh --push` commit locally and say the push was not attempted. Every test suite now runs with the switch on and a recording fake `ssh`/`scp`/`curl`/`wget`/`nc` first on PATH, and fails if anything called it.

- `pm-kit/init.sh`: installs the kit into a repository for a project name and a
  developer initial. Idempotent, never overwrites (exit 2 and nothing written when an
  existing file differs), `--dry-run`, `--no-agent-install`. Generates a profile with
  no fictional queue or deploy host and a solo ownership map, so a committed, pushed
  install reaches pre-flight exit 0.
- `tests/quickstart.sh`: extracts the README quickstart's command blocks and expected
  exit codes mechanically (marker comments) and runs them verbatim in an empty
  sandbox, once with no remote and once with a remote the publish block pushes to.
- `tests/init.sh`, `tests/conf-surface.sh` (fails with `UNREAD` / `UNDOCUMENTED` when
  the example profile or `pm-kit.conf.example` and the scripts disagree),
  `tests/ports.sh` (sync, ledger, claims) and `tests/smoke.sh` (the audited defects,
  each with a case that fails without its fix). CI runs them on ubuntu and macOS, and
  again under mawk with `LC_ALL=C`; shellcheck runs and blocks (clean at 0.9.0, policy in `.shellcheckrc`).
- Doctor checks: tokens against bindings rows, kernel block against `PROTOCOL.md`,
  placeholder, hook wiring in `.claude/settings.json` (info only), rails written
  outside list items, one index in two configs.
- Pre-flight: the `[ambient]` marker, the `unmeasured` level, `memory-fresh`,
  `rails-stale`, each open arbitration item listed with its id and title, `--`
  to end the option list (a path may start with `--`), a tool check that exits 3.
- `skeleton/pm-sync.example.sh`, rewritten: detects untracked new memory files;
  session-scoped (commits only the memory files this session wrote, per the ledger;
  `--all` as the explicit escape; fail-closed with no stdin, no jq or no ledger);
  steps aside when non-memory paths are staged; serialises on a lock in the git
  common dir (`flock`, or a portable `mkdir` lock); refuses to push when any commit
  ahead touches a non-memory path; no remote or upstream means a local commit and
  exit 0; `PM_SYNC_MSG` overrides the message.
- `pm-kit/kernel/session-ledger.sh` (which session wrote which memory file),
  `pm-kit/kernel/claim.sh` (the only writer of claim rows: `open|close|restate|abandon`,
  7th `session` field, TAB/CR/LF sanitising, `--dry-run`, `--no-commit`, opt-in
  `--push`, refusal without the dev variable), `pm-kit/kernel/profile-lib.sh`.
- `pm-kit/lint-claims-session.sh` and `skeleton/githooks-pre-commit.example`: the
  claims pre-commit gate (refuses a live row without a canonical session field and
  any blank row, warns on duplicate fields 1..4, `--dupes`, `--self-test` in both
  polarities).
- `skeleton/` templates: `OWNERSHIP.map.example`, `CLAIMS.tsv.example`,
  `gitattributes.example`, `gitignore.example`, `dev-handoff-register.example.md`,
  `CLAUDE.md.snippet`, `settings.example.json`, the optional `pm-consult-nudge.sh`
  and `pm-report-back-gate.sh` hooks.
- `pm-kit/LESSONS.md` (the incidents behind the kernel's rules),
  `pm-kit/KERNEL-MIGRATION.md` (where each rule of the previous kernel went),
  `VERSION`, this changelog.

### Changed

- `pm-kit/PROTOCOL.md`: the kernel is rewritten (protocol v3), delimited by
  `<!-- cellarman kernel: begin -->` and `... end -->`. Agent files carrying the
  previous kernel should be re-instantiated (the re-paste command is in the file).
  Consults have a declared kind and the answer's shape follows it; a goal check
  against `${PLAN_DOC}`; a bare run is reported as not measured for the build; an
  ambient STOP is reported as a warning; "could not reach its target" is its own
  result; statements from memory, the consult or a delegated agent are checked or
  labelled; on a report-back the record is written before the answer. One bindings
  table, with `${CLAIM_CMD}`, `${SESSION_PREFIX}`, `${MEMORY_DIR}`,
  `${ARBITRATION_REGISTER}`, `${PLAN_DOC}`, `${ESCALATION_POLICY}` and
  `${JOURNAL_DIR}` added. History moved to `LESSONS.md`.
  The exit-code sentence says that 1 means warnings or unmeasured checks and that 3
  means the pre-flight did not run and nothing was measured.
- `README.md` rewritten for a first-time reader: a quickstart that is a test, a
  requirements list, an illustrative consult, token cost, and a Limits table that
  says which promises a named script enforces, which depend on the model, and which
  are absent.
- `skeleton/index-seed.md` holds no moving quantity (no change-log head, build-state
  or resume point): rules, rails as list items naming a surface, standing facts,
  pointers. It passes `doctor.sh --strict` with zero warnings.
- `profiles/example.conf` and `pm-kit.conf.example` list exactly what the scripts
  read; one index naming scheme across both; the default extra rails corpus is empty.
- `skeleton/agent-example.md`: a new description, a bindings table for every token,
  optional gate wiring.
- `rails-index.sh`: an expansion graph that is not declared at all is n/a (exit 0); a
  declared one that cannot be read stays UNMEASURED (exit 1).

### Fixed

- **shellcheck-clean.** `ls | wc` / `ls | while` in `pm-preflight.sh` replaced by glob loops (same output, safe with odd file names); `tr A-Z a-z` became `tr [:upper:] [:lower:]`; unused variables dropped; an unquoted `"$MEM_BASE"` regex fragment in `doctor.sh` is now one quoted string. `.shellcheckrc` lists the four measured false-positive classes.
- **bash 3.2 / macOS: three latent defects.** `pm-preflight.sh` wrote `$FMTIDS— closure…`; bash 3.2 reads the first byte of the dash as part of the variable name, so the "headers outside the closure vocabulary" warning died with `unbound variable` (now `${FMTIDS}`). `init.sh` validated `--name` / `--dev` with glob ranges (`[a-z]`), which follow collation order in a UTF-8 locale and accept uppercase on macOS (now explicit letters); the agent-id check in `pm-report-back-gate.sh` had the same shape. `init.sh` also compared a logical `pwd` with `git rev-parse --show-toplevel`, which differ under `/var` -> `/private/var` (now `pwd -P`). Two new smoke cases guard the first two.
- **`doctor.sh` register-router findings on macOS.** BSD `sed` does not read `\t` in a pattern (it matches a literal "t"), so the DIVERGENT / BODY-WITHOUT-ROUTER / ROUTER-WITHOUT-BODY / OFF-VOCABULARY detail lines were mangled there. They now use a real TAB character.

Audit references are to the code audit that preceded 0.2.0.

- Pre-flight: slug drift consumes `PF_DRIFT_SLUG_RE`, any initial by default (A2);
  newline-safe candidate and shared-tool matching, so two new migrations no longer
  collide with themselves (A4, A5); the doctor's output is parsed anchored, so a
  topic file named `FAILOVER-notes.md` no longer STOPs, and a real FAIL is quoted (A6);
  an unset dev variable is named, not reported as a shared lane (A12); paths with
  spaces, untracked directories and renames are judged whole (A18); an empty
  `PF_QUEUE_DIR` no longer globs the filesystem root (A16); `core.hooksPath` is
  compared as a path (B7); private scratch dirs with `mktemp -d` (B6); the P8
  candidate travels through `ENVIRON`, so a path with a backslash matches its rail.
- ownership-lint: a claim is live unless its last row is closed or abandoned, so a
  `restated` row no longer erases another developer's claim (A3); staleness comes
  from `PF_CLAIM_STALE_DAYS` (A19); a hand-typed session field is recognised or
  rejected by name (A13).
- Arbitration: the id pattern and the closure vocabulary come from the profile and
  are read by the pre-flight and the doctor alike (A1, A15); `PF_ARB_STOP_DAYS`
  is honoured, as an ambient warning (A17).
- rails-index: severity no longer depends on the awk flavour or the locale (A8); an
  unconfigured or edge-less graph cache is UNMEASURED, not "MEASURED" (A7); a rail
  truncated at `PF_RAILS_TRUNCATE` (and a trigger line shortened by `catalog.sh --grep`)
  no longer ends inside a UTF-8 character.
- Doctor and catalog: no `find -printf`, `md5sum`, `grep -P` or `realpath -q` (B1-B4);
  a missing tool is UNMEASURED, never a passing line; dormancy flags only files older
  than `PM_DORMANT_DAYS` (A14); a missing memory dir is an error; `--grep` with no
  pattern is a usage error, not a hang (A11); every trigger line is harvested.
- The doctor finds the kernel block in an agent file whose marker lines carry leading
  whitespace.
- Scripts started by another shell re-exec under bash (B5); a launcher that names no
  profile; an honest `--conf` message; usage errors on missing option values.
- The seed index no longer fails the doctor out of the box; the launcher no longer
  hardcodes a profile name.

### Removed

- The kernel no longer has the PM write out escalation text for overdue items:
  overdue items are named, and `${ESCALATION_POLICY}` says what follows. The profile
  variable `PF_ARB_ESCALATION` does not exist (policy is not duplicated in a script).
- "Repeat every rail hit verbatim" and "hold the lock" (no lock tool ships).
- 91 profile variables that no script read, and the French vocabulary and the
  origin project's nouns from every script.

## [0.1.0]
- Initial release: PROTOCOL kernel, doctor, catalog, load telemetry,
  pre-flight, rails index, ownership lint, example profile and skeleton.
