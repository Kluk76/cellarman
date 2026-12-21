# Lessons

The kernel in [`PROTOCOL.md`](PROTOCOL.md) states each rule once, with its
reason, and nothing else. This file holds what was taken out of it: the
incidents behind the rules, the measurements, and the design notes that an
installer needs and a PM does not need on every consult.

Everything here was observed on the project this kit was extracted from (the
"origin project": two developers, each running several agent sessions, over
several months). Figures are that project's. They are evidence that a failure
happens, not thresholds to copy.

The PM does not read this file during a consult. Read it when you wonder why
a rule exists, or before you delete one.

## L1. Why there is no generated state file

An earlier kernel named a `<project>-pm-state.md` file and called it
"generated". Nothing generated it. The sentence sat in an auto-loaded
document, so every session read it and believed it, and no error was ever
raised until the origin project noticed it itself.

Two things follow. A false premise in an auto-loaded document is the most
expensive class of error, because it is re-read and re-believed on every
session. And the pre-flight already prints every moving quantity live, so a
state file could only be a copy that goes stale. If you want one anyway, first
answer what it would hold that the pre-flight cannot print.

The test that replaced the count: "everything called generated has a generator
you can point at". The earlier wording, "this is the only generated file", was
falsified by the edit that added a second generator.

## L2. A stale auto-loaded line is worse than a missing one

A missing rule makes a session ask. A stale rule makes it act. On the origin
project one false premise survived twenty days in four separate carriers,
because it happened to recommend the right action and so nothing ever went
wrong when people followed it. The kernel's question, "what would be different
if this were false", comes from that case.

Related: a document that is not auto-loaded ages without anyone noticing, and
a deletion should never be scoped from documentation alone. The documentation
says what was intended; the repository says what exists.

## L3. Rails: severity is an action, not a grade

When the origin's rails were first mined, 86% of the entries carried the
highest severity marker. Always red and always green produce the same
behaviour in the reader: overriding by reflex. So severity was redefined as
the action required, and a STOP rail may be set aside only one at a time, by
name, with a reason.

The two-day exception has its own incident. A pre-flight once presented the
PM's own notes from the previous night, two of them factually wrong, with the
same severity as long-standing prohibitions. A rail that recent, on the
surfaces of the work in progress, is a working note until someone checks it
against the code.

"Written" and "indexed" are different states. The miner reads list items and
backticked names only; a rail in a blockquote or a heading is in the index
file and absent from the rails index. Only a grep of the generated table
tells the two apart.

Quoting every hit does not scale. The origin's rails table reached about
21,000 rows, three quarters of them warnings. Repeating all of them produced
a wall that the orchestrator skimmed, which is why the kernel now quotes
STOPs and the warnings on the named surfaces, and counts the rest.

## L4. Claims and the session field

The claim rule was first a sentence: "name your session in the claim text".
After five days, 1 claim in 42 did (2.4%). What made it hold was a writer
(`claim.sh`, which refuses to open a claim without a session) and a
pre-commit gate that refuses a live row without the field. Hence the kernel's
rule about new rules: name the carrier, or say that the rule depends on
memory.

Before the session field existed, a matching developer initial printed "under
your open claim". Every session of a developer therefore got a pass on every
other session's claims of that developer. Measured on the live corpus: 32
open claims under one initial, all reported as "yours" to every session.

The ownership check answers in four ways:

| current session | claim's session field | result |
|---|---|---|
| unknown | any | warning: cannot tell whose claim it is |
| known | absent | warning: the initial alone does not establish it |
| known | same | yours |
| known | different | blocked: another session of the same developer |

The warning on "unknown" matters when a corpus of older rows without the
field is migrated: if unknown passed, the old false pass would be back on the
first day.

A claim row carries a developer initial, not a person's identity, and the
claims file is union-merged, so duplicates appear instead of conflicts. The
gate warns about duplicates and never removes them.

## L5. The index is truncated silently

An index that is too large does not fail to load. The read returns a
successful-looking partial view, and what is missing is the end of the file.
That is where the routing table and the register of shipped work usually
sit, so the PM advises without them and does not know.

The byte budget did not catch it. Token density depends on what the text is
made of: the origin's index, dense with markers and abbreviations, cost about
twice as many tokens per byte as plain prose, so the file was past the read
limit while still under its byte budget. The calibration method in
`PROTOCOL.md` ("Budgets") is the result: measure the wall on your own text
with the tool the PM uses, and set the budget under it.

The same happened to register files: two of them were being truncated
silently at about 204 KB. That is why the kernel says to grep the shipped
register and not read it.

## L6. Compaction does not hold, admission does

The origin's index was compacted from 158 KB to 45 KB over a month and then
sat within a few percent of its cap for six weeks, refilling at several
kilobytes a day. Each pass was used up within days. What holds the size is
the admission tests applied at write time.

One lever lowered the pressure instead of moving it: promoting a rule into a
document the project auto-loads. The rule then fails the novelty test and
leaves the index for good. Everything else relocates bytes from one
always-read place to another.

Compression has a cost that the byte count hides. Rails squeezed into marker
shorthand lose their condition and their reason; the model can match the
keyword and cannot judge whether the rail applies. And when every line is
bold and red, nothing ranks. Prefer a full sentence with its reason, or a
pointer.

Triage a pass by asking whether a section has a host file that already
carries its content, not whether it is verbose. Sections with no host file do
not move without a human ruling, and running small passes over them wastes
the session.

## L7. Relocate before you rewrite

Twice, a line was compressed first and "moved" second. What moved was the
paraphrase; the original was gone, and the result was shorter, coherent and
wrong. Conservation checks must grep for tokens from the source text, not
from the rewording.

A scripted line replace once removed five index lines unrecoverably. The edit tool fails visibly when its target
text has changed. A scripted replace does not.

Before a large pass, the origin snapshots the whole index into an archive
directory. Git also holds every version, so past a handful the snapshots are
duplication.

## L8. One writer at a time

An automatic memory sync committed whatever was on disk whenever any session
used git. With several sessions on one clone, it committed a neighbour's
half-written file as if it were finished, and produced hundreds of commits a
month. The fix was to scope the sync to the files the calling session wrote
(the session ledger) and to refuse a push when the branch carries anything
but memory commits.

The kernel asks for one hygiene pass at a time. No lock tool ships with the
kit; the rule currently depends on the PM re-reading before each write.

A consequence worth knowing: where an automatic pusher exists, a commit is
not a local act. Do not chain a push and a deploy in one command line on the
assumption that only your commits are going out.

## L9. Exit codes read through a pipe

`a | b` returns the status of `b`. Four times in ten days, across two
sessions and three commands, a result was misreported because of it: a
rejected push followed by a printed "pushed", and a failed rebase reported as
exit 0, which left the tree in an intermediate state that later steps treated
as clean. The rule in the kernel is general for that reason.

A second trap: one exit code over two checked locations. The code said that
something differed and did not say where; the lines above it did. Read the
verdict lines first.

## L10. Hand-maintained counts and ages

An arbitration register carried a hand-written "N days open" field. Of eleven
open items, nine had a stale age, eight of them past the escalation threshold
while reading "0 days". A hand count goes stale on the reassuring side. The
age is now computed from the date inside the item's identifier.

The same applies to anything written into memory: a count, a queue state or a
"next free number" is true on the day it is written and read as true
afterwards.

## L11. Closing an item

A register that marks closure with a word is read by a pattern, and an open
vocabulary read by equality gives false results in both directions: a
near-miss spelling closes an item silently, and a word outside the list
leaves it open indefinitely. The closure form belongs in the profile and in the register's own
header, anchored and checked. The kit's scripts still hard-code the origin's
closure words; see the README's limits.

Two human rules came from the same register, both recorded as lessons by the
origin project. The author of a question does not close it. And correcting a
false premise in a question is not answering it; re-read what was asked.

An earlier kernel had the PM write out the escalation text for overdue items,
ready to paste. The origin withdrew that by ruling. The kernel now names the
delay and defers to `${ESCALATION_POLICY}`, which each project sets.

## L12. Delegated work

A subagent's "pass" or "deployed" is a claim, and an agent that read a change
has not run it. A reader does not replace an executor.

Subagents inherit the permissions of the session that starts them. "Do not
push" in a prompt is advice. The only enforcement is checking what the agent
did after it returns.

Text produced by an agent is not a source either. A PM that records an
orchestrator's summary as fact serves it back later with the authority of
memory. Hence the provenance label on recorded facts.

## L13. Negative findings

"No caller", "never clicked", "not used anywhere" were recorded as facts and
outlived the code that made them true. A negative finding has no artefact to
contradict it when it goes stale. Date it, say how it was established, and
when it proves wrong, correct it where it was written.

Twice in one audit, a probe reported an absence that was really a failure of
the probe. Check that a probe can find a known positive before believing its
negative. The kernel's "unmeasured" is the general form.

## L14. Sandboxes and global names

A sandbox proves syntax and behaviour. The object a new name would collide
with is exactly what the sandbox left out, so anything that creates a name in
a shared namespace is checked against the real target.

## L15. Environment constants in shared tools

Host addresses, shell and operating-system assumptions, interpreter versions
and paths differ per machine, and the developer who wrote a shared tool is
usually the only one who has run it, so that machine becomes an unstated
assumption. Copies of such a value also live in onboarding documents and
shell snippets that no build touches.

## L16. A hook cannot detect its own absence

Git reads hooks only from the directory named by `core.hooksPath`. A clone
without that setting commits with no gate and no message. On the origin
project one developer's clone was found without the setting while the gates
sat in the repository. The
check therefore lives in the pre-flight, which runs whether or not the hooks
do. The same is true of the Claude Code hooks in this kit: nothing verifies
that `.claude/settings.json` wires them.

## L17. Detectors that always fire

A warning printed on every run stops being read. The pre-flight
kept one such warning for projects without a deploy target. Where a check has
nothing to measure it should say "not applicable" once and stay quiet.

## L18. Deploys that do not delete

A deploy that copies files without deleting leaves removed files alive on the
target, and a verification that compares only tracked files cannot see them
(measured: two deleted files stayed reachable after a clean deploy and a
clean verification).
The kit has a profile variable for this and no check that uses it.

## L19. The catalog and trigger lines

The catalog is regenerated on each call, so its file list is always current.
Its trigger lines are only as good as the files' own `> Trigger` lines. On
the origin project 44% of topic files had none after six weeks of "fix them
when you touch them", and for those files the catalog matches on path and
title only. A present trigger line that no longer describes its file is
worse: it routes away from the file, and the audit, which looks for absence,
cannot see it.

## L20. Journals

Routing and journaling are different jobs. On the origin project 44% of the
index was one section's dated journal. Moving dated entries into topic files
cut the index by more than half with nothing lost.

Projects that keep a journal directory should rotate to a new file before the
current one reaches the size the read tool returns whole. A file that has
reached the limit has already been truncating for days.

## L21. The pre-flight output is a fixed cost of every consult

Every consult reads the whole pre-flight output before it reasons, so its size
is paid each time, whatever the build. On the origin project a run with no
paths printed 127 KB, and 94 % of it was rails keyed to the always-checked
governance files, printed in full on every run. Folded into one row per file
(the count per severity and the command that shows them) the same run printed
about 9 KB, with the same verdict and the same exit code, because the counters
are taken before anything is printed.

Fold what does not depend on the build, and keep the count. The detail stays
one flag away (`--ambient-full`) and is never dropped from `--json`; a rail on
a path the caller named stays verbatim, because that is the build's own.

## L22. A skill body is injected whole on every load

The same cost appears one level up. A skill's body is loaded entirely each
time the skill is, so every line in it is paid for per load. On the origin
project three skill bodies had grown to 130 to 200 KB, because each rule's
one-line "tell" pointing at a reference file had itself swollen, over time, to
about 1 KB of story. Moving those entries verbatim into per-domain reference
files of about 25 KB, and leaving a one-line symptom index in the body, brought
the bodies to 26 to 30 KB with no rule dropped (a line-level conservation test
checked that every moved line exists in exactly one place).

An index line names the symptom; the reference holds the story. A pure
prohibition with no warning symptom to recognise stays in the body, because
nothing would send the reader to the reference for it.

## L23. Test processes outlive the test that started them

Agent sessions start test processes all day: throwaway HTTP servers, test
databases, OCR or browser workers, mutation runs that relaunch a test dozens of
times. Each one is cheap. On a developer laptop with 8 GB of RAM they are not
cheap together, and nothing in the agent loop notices when they are left
behind: the test reports green, the agent reports done, and the process keeps
running.

Measured on the origin project, one afternoon: about 650 orphaned PHP
built-in server processes, six hours old, from one test file. Its cleanup was
correct for the process it knew about. The server ran with several worker
processes (`PHP_CLI_SERVER_WORKERS`), and PHP does not stop the workers when
the master is killed, so every run left its workers behind, and a mutation pass
ran it some 160 times. The same day, a finished sub-agent still showed as
"waiting on shells", a test database had been up for 23 hours, and one
mutation bench ran eight OCR workers in parallel.

What held up:

- **One helper starts every test server**, with a watchdog that stops it when
  the test process disappears (normal exit, fatal error, timeout, `SIGKILL`),
  and that stops the server's **children before the server** (`pkill -P`, or
  its own process group). A test that hand-rolls `proc_open` or `&` gets
  neither. Prove the helper by polarity: kill the parent with `SIGKILL` and
  count what is left; the old helper left 4, the fixed one 0.
- **Shared test services stop themselves when idle** (a database that shuts
  down after N minutes without a client), so a forgotten one costs minutes,
  not days.
- **Cap the parallelism of mutation and benchmark runs** in the brief (two to
  four workers), never "one per CPU": the developer's other sessions share the
  same machine.
- **End of a lot = a sweep**: list what still runs (`ps` sorted by memory, the
  count of test servers, the size of the agents' temporary directories), stop
  what this session started, and stop finished sub-agents that still hold
  shells. Name, do not kill, what belongs to another session.
- `pkill -f <pattern>` also matches the shell that runs it, whose command line
  contains the pattern (exit code 144). Use `pgrep` first, or a pattern that
  cannot match itself (`[x]yz`).

A pre-flight warning that counts long-lived test processes, free memory and
the size of the agents' temporary directories turns this from vigilance into a
measurement. Vigilance is what failed here.

## L24. Run a mutation-embedding full suite once, on the final code

A test that embeds its own mutants reruns the whole test once per mutant: a
hundred runs or more, 25 to 60 minutes. A lot workflow that says "re-run the
tests" at every step then pays that price at every step. Measured on the origin
project, one lot of 134 changed lines ran that full suite 5 times (the builder
twice, the mutation verifier, the fix agent, the re-check): 3.5 hours for one
lot. Four of the five runs measured nothing new. The owner's ruling: "control,
yes; 50,000,000 times, no". Cut the duplicate runs, never the verification.

What held up:

- **Fast mode is the default at every step**: the test on the real candidate
  code only (the child mode, no embedded mutants), plus only the mutants the lot
  adds or whose mutation target (the "needle", the text a mutant rewrites) sits
  on a changed line (a filter).
- **A grep proves that every existing needle on a file of the lot is still
  present verbatim.** A vanished needle makes the full suite fail, and that
  failure took most of an hour to appear; the grep shows it in seconds.
- **The full suite runs once, on the final code.** In the lot workflow: the
  mutation verifier runs it once (in parallel with crafting its own mutants);
  the re-check runs it again only if a fix round happened, so two at most. Never
  in the builder, never in the fix agent, never twice on an unchanged tree (same
  `git write-tree` hash: reuse the measured result and say so).
- **Run it detached** (`nohup setsid <cmd> > file 2>&1 &`, then wait for its
  summary line), and never two heavy suites in parallel.
- **Neighbour tests outside the lot** run in fast mode once; full only when
  their mutants target a file of the lot. Tests without embedded mutants are
  fast: run them normally.

**Superseded for the lot itself by L39 (0.5.8): no step of a lot runs the full suite any more; the
touched suites go to a queue outside the lot.** The fast mode and the needle grep above still hold.

The guarantee is unchanged: every mutant still runs against the final code,
once. `skeleton/workflow-lot.example.js` carries this as one `BUDGET` text
injected in the builder, verifier, fix and re-check prompts.

## L25. Memory hygiene that depends on someone noticing is never done

Measured on the origin project: 55 topic files stood past the doctor's 80 KB cap and nobody saw
it. The doctor listed only ten of them (`head -10`), without a count, among about 150 other
warnings; the files kept growing, and a manual pass later cut them all in one session.

What held up:

- **The check says the total.** Check 6 now prints one distinctive line, `MEMORY HYGIENE DUE: N
  topic file(s) over X KB (largest ...)`, then the ten largest and `... and N more`. A truncated
  list that does not say it is truncated reads as "ten files", not "fifty-five".
- **The PM does the work, not the human.** The kernel's "Memory hygiene" paragraph makes three
  duties automatic: split on write at `${TOPIC_SPLIT_AT}` (below the doctor's cap, so a file never
  reaches it), catch-up in the same consultation when the doctor reports a file over
  `${TOPIC_CAP}`, and an alert (`MEMORY HYGIENE DUE` as the first line of the reply) only when a
  split could not be done.
- **The split method is fixed**: the file stays at its path as a pivot (title, trigger line,
  current state, list of compartments, rule for the next entry); the rest moves verbatim to
  `<base>/<base>-part-NN.md`, each with its own trigger line; relative links gain `../`; byte-for-byte
  conservation is verified before anything is committed.

## L26. A watcher that lives only while a session relaunches it cannot see a dead lot

`pm-kit/kernel/lot-watch.sh --run <runId> --wait`, launched in the background after
a lot, watches that lot. It dies with the session that started it. On the origin
project a lot ran for an hour and a half before anyone saw that its build agent
was replaying nine full test suites, and another lot died without any alert. A
watcher that only exists while a session relaunches it cannot see a lot whose
session is gone: no process, no end file, nothing to attach to.

What held up:

- **A timer, not a session.** A `systemd --user` timer (every 5 to 10 minutes)
  runs `lot-watch.sh --watch-all`: one pass over every active run of the project,
  a hook per new alert (`PF_LOT_ALERT_CMD`), a hook per run that ended
  (`PF_LOT_DONE_CMD`), and a `last-pass` timestamp. No timer, no `last-pass`: the
  report and `--summary` say "automatic watch silent" once it is older than
  `PF_LOT_DEADMAN_MIN`. A watcher needs a dead-man switch, or a stopped timer
  looks exactly like a quiet day.
- **The end of a run triggers a sweep.** The done hook removes what the run left
  (finished worktrees, orphaned test processes, scratch copies of trees). A run
  without an end file whose session transcript and agent transcripts have all been
  still for two hours, with no attached process, is reported as ABANDONED (an
  information line, never an alert) and swept once like a finished run.
- **The timer runs from a detached, LOCKED copy of the kit**, not from a
  developer's working tree: a `git worktree add --detach <dir> origin/main`, then
  `git worktree lock <dir>` so that no prune or sweep deletes it, and the timer's
  command first moves it to the current `origin/main` (`git fetch`, then
  `git checkout --detach origin/main`) on every pass. The unit then runs the
  committed script, never a half-edited one, and a pushed fix reaches it by itself.
  `lot-watch.sh` finds the project's Claude folder from the repository's COMMON git
  directory, so it gives the same answer from the copy and from the main checkout.
- **Dedupe across the two forms.** `--wait` and `--watch-all` share one memory
  (`PF_LOT_STATE_DIR`, keyed by alert type, run and agent, not by the text with its
  changing duration), so a pager is not called twice for one alert; an alert that
  went away and came back is sent again.

macOS has no `/proc`: the script exits 3, "not measured: needs /proc (Linux)", and
claims nothing.

## L27. Mutants embedded in a test run in series; launch them in parallel, under tokens

L24 cuts the duplicate full suites. The one that remains is still serial: a test
that embeds its mutants plays them one after another. Measured on the origin
project: a full suite of about 25 minutes became 6.6 minutes, and another of 535
seconds became 140 seconds, with the same verdicts, by changing the launcher and
nothing in the tests' meaning.

What held up:

- **A parallel launcher with global tokens.** The mutants are fanned out to a small
  number of workers; the number of heavy tests running at once is capped by `flock`
  tokens that live outside any one run (a tmpfs directory), so two lots of the same
  machine cannot each start their own pool and exhaust the memory. Keep the cap low
  (two to four), as L23 says.
- **Stop at the first FAIL of a mutant.** A mutant is killed as soon as one
  assertion goes red; the rest of that mutant's test is wasted time. The summary
  line still names every surviving mutant.
- **The full suite is opt-in.** An embedding test refuses to start without a child
  mode or a filter unless a switch (`BENCH_FULL_SUITE=1`) is set, exit code 2 in
  about a second. Only the mutation verifier and the re-check set it. L24's "never
  in the builder" stops being a sentence in a prompt and becomes a refusal.
- **A gate refuses the serial loop.** Having a parallel launcher is not enough: on
  the origin project a new test written the day after it landed passed the opt-in
  gate and still played its 31 mutants one by one, more than 25 minutes. A
  pre-commit check now refuses a test that embeds mutants without calling the
  shared launcher (a call quoted in a comment does not count); existing serial
  tests sit in a baseline that can only shrink, and an exception needs a written
  reason. Give the launcher one function that owns the whole parent loop: the
  serial loop spread because it was copied from test to test.
- **A wrapper for every test**: hard timeout, exit code read for you, a heartbeat
  file (what `lot-watch.sh` reads as `PF_LOT_HB_DIR`), and a result cache keyed by
  the tree hash plus the command, so "never twice on an unchanged tree" is
  mechanical.

## L28. Two lots of one session share a scratchpad

Claude Code gives a session one scratchpad directory, and every lot started in
that session uses it. Small lots run side by side (see the workflow example), so
their agents write into the same directory with the same habitual file names:
`f`, `out.txt`, the copy of a file at `origin/main`. One agent can then read, or
delete, the result file of another lot's agent. The origin project noticed it when
writing the end-of-run sweep, which must not remove a scratchpad folder while
another run of the session is still active; it did not record a wrong verdict, so
treat this as a hazard seen from the design, not as a measured incident.

Give every agent its own subfolder: `$S/<runId>/` (`S` = the scratchpad), created
first, used for every copy, script and output, and never `$S` itself. The run id is
in the worktree's name, so an agent can derive it without being told. The same
folder name is what the done hook of L26 removes at the end of the run.

## L29. A full-suite alert must judge the real test process, not its envelope

`lot-watch.sh` alerts when a process that runs a test embedding its mutants has no
child-mode variable in its environment during a build or fix phase. The first
version fired on tests that were correctly filtered (measured on the origin
project, 11 December 2026). The command line of a wrapper
carries the test's path as an argument, but the variable sits in the environment of
the process the wrapper starts, not of the wrapper: `timeout 540 env X_BENCH_CHILD=1
runner.sh test.php` has the path on three processes and the variable on one. The
agent's own `sh -c "..."` shell is the same: it names the test, it does not run it.

The rule: judge only the process that actually executes the test. Skip a shell
`-c`, a launch wrapper (`timeout`, `env`, `nice`, `nohup`, `setsid`, `stdbuf`,
`ionice`, `flock`, `time`, `chrt`, `taskset`) and a `.sh` script; the descendant is
judged in its place, and a bare test next to a wrapper still fires. Skip a test that
does not exist at `origin/main` (new in the lot: its mutants are the lot's own).
Prove each case by polarity: the `--self-test` has one fixture per skipped shape and
one that must still fire.

## L30. An orphan sweep must spare a worker detached on purpose

A job launcher that detaches itself (`setsid`, `nohup`) is adopted by init, so the
process table shows it exactly as it shows a leaked process: parent 1, old. A sweep that
kills "orphans older than N" then kills a test suite that is alive and bounded. It
happened on the origin project: a full suite of 43 minutes was killed in the middle.

Age and parentage cannot tell the two apart; the process itself can. Let a detached
worker state its own bound (`--timeout <s>` on its command line) and spare it, with its
descendants, until that bound plus a short grace; no readable bound means no protection,
so a spare rule never protects a process for ever. Let a service with an idle watcher
(one that stops it when nobody uses it) be spared only while the watcher is alive. Test
both sides by polarity: a bounded job lives, the same job past its bound dies, the
service dies once its watcher is gone.

The same family: a figure that was not measured is written "not measured", never `0`
(a duration, a slot count or a pass count of 0 reads as a fact), and a stuck-agent alert
re-reads the journal after its second sample, since a result that arrives during the
sample proves the agent was not stuck.

## L31. Measure before blaming the machine

Lots were slow, and the first suspects were the usual ones: too little memory, too many lots at
once. An audit of a month of runs measured otherwise. Two causes carried the time. First, the
throw-away database server the tests start generated a TLS certificate at every start (8 to 25 s of
CPU each time; with a certificate supplied, 0.2 s). Second, short tests waited in the same queue as
the long suites: 66 hours of waiting for 22 hours of execution. Neither memory nor the number of
lots was the cause, and lowering the number of lots would have changed nothing.

The remedies were all about the queue and the start-up, not the machine: ship the certificate with
the test server; give short tests a token lane of their own; make the queue fair (at most N suites
per working tree, and a waiting suite goes before the mutants of another). The rule: when a
pipeline is slow, add up where the time goes per step (waiting vs running, per phase) before
touching a limit, and keep the figure that proves the cause next to the remedy.

## L32. The fix round starts only on a blocking defect in the code

A lot ran a fix round (a fixer agent, then a re-check, then a full suite) whenever a verifier
confirmed any finding. The audit found that round in 97 % of the lots, and 99 of them had no
blocking defect at all: a missing test case, a wording, a nit. That was 22.9 hours of fixing and
re-checking for findings nobody needed fixed by a machine.

Give the severity a definition both verifiers share (blocking = a defect of behaviour in the
delivered code, with the code file named; should-fix = a gap in a test, a text, robustness without
visible effect; nit = the rest) and start the round only for a blocking finding outside the test
directory. A round that does start handles every blocking finding. The other findings go into a
`to_triage` list returned to the orchestrator, who fixes them or sets them aside in one line; they
do not change the verdict. The verdict still never reads "ready" when a verifier died or the build
gates are red. A blocking finding limited to the tests leaves "needs fixes" without starting
anything. See `skeleton/workflow-lot.example.js` (`isCodeBlocker`, `fixPlan`, `deferMinor`).

## L33. Verify by risk, not by size

Verification effort tracked the size of the diff, so a one-line change to a price rule got the same
(light) treatment as a CSS tweak, and a large, harmless page got the full one. Size is the wrong
axis; the cost of a silent error is the right one. Use three levels and decide by the highest that
applies:

1. Text, CSS, a label, documentation: syntax check, pre-commit hook, a before/after capture. No lot.
2. Ordinary logic (a page, a reader, a form): one builder agent, the test in fast mode, two to four
   mutants of the diff, the orchestrator reads the diff itself (a separate reviewer adds little),
   and a new reader is played once against the real production schema, read-only.
3. Money, access, derived writers, migrations, a push to an external system, a file loaded
   everywhere: the full lot; the full suites it touched go to a queue (L39).

When in doubt between two levels, take the higher. Never split a level-3 subject to make it pass as
level 2. No step of the lot runs a full suite (L39).

## L34. A test whose schema was typed by hand is green and wrong

Twice in one day a new reader passed its test and then failed on production: the test built its
tables from a schema written by hand, from memory, and the writer had remembered columns that do not
exist. The test and the code agreed with each other, and with nothing else.

Take the schema from production (a `--no-data` dump), never from a person, and make the pre-commit
hook refuse a `CREATE TABLE` of a production table inside a test (the test asks a helper for the
production definition). Then play each migration on the same engine and version as production: a
test database on a different engine (MariaDB against MySQL 8, say) accepts statements the real one
rejects (`ADD COLUMN IF NOT EXISTS`, `DROP INDEX IF EXISTS`), so "green on the test engine" proves
nothing about the migration. And play a new reader once against the real schema, read-only, with
the cases injected in memory, before any deploy.

## L35. Every deploy ends with a smoke, and "deployed but red" has its own exit code

A deploy that copies files and returns 0 says the copy worked, not that the application does. The
page that was deployed can fail to compile on the server's interpreter version, or fail at its first
query on a column the migration has not yet created, and nobody sees it until a user does.

End the deploy script with a smoke that costs seconds: a syntax check of the deployed files on the
server itself, a GET of each page the deploy touched (an authenticated one answers 200 or a
redirect to login, never 500), and a search of the server's error log for fatal errors written since
the copy started. Give the result its own exit code, distinct from "the deploy failed": the files
are live, the state is red, and the person must fix it now rather than retry. A caller that reads
"0" as "done" and a caller that reads "non-zero" as "nothing happened" are both wrong about that
state, which is why it needs a code of its own.

## L36. A cleanup trap on TERM must exit, or `timeout` stops nothing

`trap 'rm -rf "$TMP"' EXIT INT TERM` looks like hygiene. On SIGTERM bash runs the handler and then
carries on with the next command: the script that `timeout` was asked to stop finishes its whole run,
only later and without its temp directory. A caller that bounded the command (an agent told to wrap
slow commands in `timeout`) believes the bound holds and waits anyway; an agent harness that moves a
long command to the background leaves the agent alive « waiting on a shell » after its report.

Keep the cleanup on EXIT and make the signals leave:

    trap 'rm -rf "$TMP"' EXIT; trap 'exit 143' TERM; trap 'exit 130' INT

`exit` inside the signal handler fires the EXIT trap, so the cleanup still runs exactly once. Prove it
the cheap way: `timeout 8 your-script` must return 124 in about 8 seconds and leave no child behind.

## L37. A self-test that burns CPU bounds its loops and kills the whole tree

A test case needed "a process that computes". It started `( cd dir && sh -c 'while :; do :; done' & echo $! )`.
`$!` named the list subshell, not the shell running the loop, and the cleanup killed only that pid: the
loop survived the test, and survived again each time the test was interrupted. Two cores sat at 100 % for
80 minutes before another session noticed.

Three habits prevent it. Bound every loop a test starts (`i=0; while [ $i -lt 30000000 ]; do i=$((i+1)); done`
runs for seconds to minutes, then ends by itself), so a test killed before its cleanup leaves nothing
endless. Launch the helper directly, without a subshell list, so that `$!` is the process you will kill.
Make the cleanup kill the children too (`pkill -KILL -P "$pid"` before `kill -KILL "$pid"`). Then prove it:
after the test, list the processes whose command line matches the loop.

## L38. A result cache must key on every input the measurement reads, not only on what git sees

A pre-flight verdict reused for a few minutes is a good idea until the state it measured changes without
git noticing: a deploy, a write in production, a service restarted, a file ignored by git. The reused
verdict then says "green" about a world that no longer exists, and it says it in the reassuring direction.
Key the cache on everything the measurement reads (HEAD, the working-tree status, the arguments, the
versions of the tools it ran) and give the caller a way to force a fresh run for the changes git cannot
see. Print the age of a reused result every time, so nobody mistakes it for a new measurement.

## L39. Full suites leave the lot: one queue, played before a deploy and at night

L24 allowed one full suite per lot, two after a fix round. On the origin project that was still too
much: full suites were 2.6 % of the test runs and 34 % of the test time, on a machine several sessions
share. They also measure something a change rarely touches: whether the test can still see every defect
it was ever built for. Nobody needs that answer before each small change.

What replaced it:

- **No step of a lot runs a full suite**, the mutation verifier included. Fast mode (L24) and the needle
  grep stay mandatory, so the mutants that concern the change are still played on the final code.
- **The lot returns `full_suite_queue`**, the embedding tests it touched. The orchestrator puts them in
  one durable queue, without duplicates, played one at a time, never in parallel.
- **The queue is played twice a day at most**: before a deploy, only the tests the change touched; at
  night, the queue and then every embedding test whose inputs changed since its last green run.
- **The refusal is mechanical, in every language of the test base.** An embedding test started with
  neither a child mode, nor a filter, nor the opt-in switch exits 2 in a second. A test whose documented
  default command plays every mutant will be launched that way by the next agent that reads its header:
  guarding the tests of one language only leaves that door open.
- **The night job gets the interpreters the tests need.** A service manager starts with a bare `PATH`: four
  tests were red or without verdict one night because `node` was installed per user. A red that comes
  from the environment hides the real ones.

What it costs: a needle broken by someone else's change, or a mutant that stopped being killed, is seen
the next morning and not within the lot. Read the night's result at the start of a session.

## L40. Bind the bounded fix round to the plan's criterion, never to severity

L32 started the single fix round only on a blocking defect in the code. That removed the waste, but
it created a gap: a finding tied to a criterion of the plan (a mutant of that criterion left alive, a
wrong audit message) was graded should-fix, went to the triage list, and came back as a second round
by hand. Two measurements on the origin project frame the choice:

- fixing every should-fix cost 22.9 hours over 99 lots that had no blocking defect at all;
- fixing only the blocking ones sent the criterion-linked findings to a second round outside the lot,
  about 12 minutes per lot.

What binds the two is the criterion, not the severity. The verifier gives each should-fix a `plan_ref`:
`C<n>`, the criterion of the plan it violates, or `trace` for a wrong message or audit trace in code.
The workflow then PROMOTES the finding in code, never on the verifier's word: `C<n>` must be written in
the plan (word boundary, after upper-casing) and the file must belong to the build (or be a test);
`trace` must be a text-kind finding about a message / trace / audit / journal / log, in a code file of
the build (not documentation or CSS). A `decision` is never promoted. The round still runs once; a
promoted finding that is not fixed or not confirmed keeps the verdict at "needs fixes".

The same release closes a hole next to it: a verification that is incomplete (a verifier died) must
never end "ready", even when the fix round succeeded, because what nobody checked is not green.
