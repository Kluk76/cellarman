// workflow-lot.example.js - an OPT-IN example of a Claude Code Workflow script for one
// "lot" of work (a unit your PM agent has already planned). It is an example, not kit
// code: init.sh does not install it. To adopt it, copy it to .claude/workflows/lot.js
// and adjust the three things marked ADJUST below.
//
// The design it keeps, in order:
//   1. the triage decision (solo | mutation | full): given by the orchestrator in args.decision
//      (it knows the plan: no agent runs), or else a five-question grid over the plan (no file is read)
//   2. the build runs in an isolated git worktree and COMMITS NOTHING
//   3. a mutation verifier ALWAYS runs (unless the decision is solo): a green test proves
//      nothing until it has been seen to fail on the defect it guards
//   4. a second, read-only reviewer runs for every non-solo decision (about a minute; it
//      found the silent defects a mutation cannot name)
//   5. a synthesis re-checks every finding itself and returns a structured verdict
//   6. ONE bounded fix round, started ONLY by a blocking defect or by a PROMOTED should-fix (one
//      tied to a criterion of the plan, decided in JS; the other findings are returned as `to_triage`): a Sonnet agent fixes the confirmed findings in the SAME
//      worktree, then a read-only agent re-applies each original mutation (it must now
//      go red) and re-runs the lot's tests in fast mode. Never a second round;
//      what is left comes back as needs_fixes. The workflow STOPS before any commit.
//
// FINDINGS ARE TYPED (kind = mutation | lecture | decision). A finding about BEHAVIOUR is a
// `mutation` and carries a replayable script; a finding about text (a comment, a label, a doc)
// is a `lecture` and carries a grep that proves the defect and a `check` that will prove the
// fix; a choice that is not the builder's to make is a `decision`: it goes to the orchestrator,
// never to the fixer, and does not fail the verdict. The final verdict is judged on the kind of
// the CONFIRMED finding, never on the kind the re-checker declares.
//
// LIGHT RESULT: the workflow returns a short object (under 4k characters), not every agent's
// report: the orchestrator re-reads it at each turn. The detail of each agent stays in the run
// journal. The graph agent of earlier versions is gone: it measured "hot" files, but could
// never remove the second reviewer (unmeasured = review), so it cost a pass for nothing.
//
// TEST BUDGET (the budgetFor() text below, injected in every prompt that runs a test): a test
// that EMBEDS its own mutants reruns the whole test once per mutant (100+ runs, 25-60
// minutes). Measured on the origin project: one lot of 134 changed lines ran that full suite
// 5 times (builder twice, mutation verifier, fix agent, re-check) = 3.5 hours. Cut the
// DUPLICATE runs, never the verification: every step runs in FAST mode (real code only, plus
// the mutants the lot touches). NO STEP runs a FULL suite: the lot returns `full_suite_queue`, the
// embedding tests it touched, and the orchestrator plays them OUTSIDE the lot, one at a time: the
// touched ones before a deploy, the others at night (LESSONS L39). Your embedding tests refuse to
// run unfiltered without an opt-in switch (BENCH_FULL_SUITE=1 here), reserved to that queue.
// Every test goes through ONE wrapper (TEST_WRAPPER) that bounds it in time, reads its exit
// code, caches the result by tree hash and takes a global lock. lot-watch.sh (pm-kit/kernel)
// reads LOT_RUN_ID from the processes' environment to attach them to their run.
//
// ADJUST 1: TEST_WRAPPER is your test launcher (see the contract in budgetFor()); without one,
//           delete the wrapper sentences and keep the rest.
// ADJUST 2: TEST_DIR_RE is where your tests live; a confirmed finding naming a file there lets
//           the fix agent edit that file even if the build did not stage it.
// ADJUST 3: the build and verifier prompts say "the project's linters and pre-commit
//           hook"; name your real commands there if you want them run verbatim.
//
// This file is NOT executed by the kit's test suite; only its decision logic was
// checked by hand (see CHANGELOG 0.4.1 and 0.4.2). Treat the prompts as a starting point.
//
// args = { lot: 'short name', plan: '<the PM plan, pasted as is>', files?: ['src/a.ext', ...],
//          decision?: 'solo' | 'mutation' | 'full', answers?: [...] }

export const meta = {
  name: 'lot',
  description: 'One planned lot: triage decision, build in an isolated worktree, mutation verifier + one reviewer (non-solo), synthesis, one Sonnet fix round with a targeted re-check; typed findings, light result; stops before commit',
  whenToUse: 'A lot already planned by the PM agent (plan pasted in args.plan), claim taken. Useful when a mistake would be SILENT (access, derived data, a file loaded everywhere). Not for styling or a one-line fix.',
  phases: [
    { title: 'Triage', detail: 'args.decision from the orchestrator (no agent), else the five-question grid -> solo / mutation / full' },
    { title: 'Build', detail: 'isolated worktree, tests in fast mode (never the full suite), project linters and pre-commit hook, no commit', model: 'sonnet' },
    { title: 'Verify', detail: 'mutation always, tests in fast mode (never the full suite); one merged reviewer for every non-solo decision' },
    { title: 'Synthesis', detail: 're-checked findings as structured data, verdict, what the builder missed' },
    { title: 'Fix', detail: 'one bounded Sonnet round in the same worktree, then mutation re-check, tests in fast mode; full_suite_queue returned', model: 'sonnet' },
  ],
}

// Speed: prefer SMALLER lots (a few files each) and run several runs of this workflow in parallel when their
// file lists do not overlap (distinct pending-migration names; finalize and commit them one after the other).
// Never lighten verification to save time. Never message an agent of a run that is still going: the harness
// starts a second copy of it that edits the same worktree. To change the plan, edit the plan file, or stop and relaunch.

if (!args || !args.plan) throw new Error('args.plan is required (the PM plan, pasted as is)')
const LOT = args.lot || 'lot'
const PLAN = args.plan
// ADJUST 1. The test launcher: `<wrapper> run -- <cmd>` (bounded run, rc of the test, 124 = timeout),
// `<wrapper> start -- <cmd>` (prints an id) then `<wrapper> wait <id> --max 540` (rc 0 = done, 75 = still
// running and healthy: call wait again, 124 = STUCK: report it, do not loop). Contract: hard timeout,
// heartbeat file, result cache keyed by the tree hash + command, one global lock for heavy tests.
const TEST_WRAPPER = 'bin/test-wrapper.sh'
// ADJUST 2. Where the project's tests live.
const TEST_DIR_RE = /^(tests?|spec|__tests__)\//
// Shell snippet that recovers the run id from a worktree named .../worktrees/<runId>-<n> (used before the build reports its path).
const RUNID_SHELL = `$(git rev-parse --show-toplevel | sed -E 's#.*/worktrees/(wf_[0-9a-f]+-[0-9a-f]+)-[0-9]+$#\\1#')`
// Shared text injected in every prompt that runs a test (build, verifier, fix, re-check).
function budgetFor(runId) {
  const rid = runId ? runId : RUNID_SHELL
  return `TEST BUDGET (applies to every step; cut duplicate runs, never the verification):
- A test that EMBEDS its own mutants (its code loops over mutated copies and reruns itself for each) is a "full suite": it reruns the whole test once per mutant (100+ runs, 25-60 minutes). Read its header to find its two switches: a child mode (the real code alone, no mutants: seconds) and a mutant filter (only the named mutants).
- FAST MODE (the default at every step) = the test in child mode on the candidate, plus ONLY the mutants the lot adds or whose mutation target (the "needle", the text a mutant rewrites) sits on a line the lot changed (use the filter). Before running, grep that the needle of every existing mutant aimed at a file of the lot is still present verbatim in the candidate: a vanished needle makes the full suite fail later, in the queue, so catch it here in seconds.
- MANDATORY WRAPPER: \`export LOT_RUN_ID=${rid}\` once (so the watcher attaches your processes to this run), then launch every test through \`${TEST_WRAPPER} run -- <cmd>\` (bounded, rc of the test, 124 = timeout) or, for a long test, \`${TEST_WRAPPER} start -- <cmd>\` then \`${TEST_WRAPPER} wait <id> --max 540\` (rc 75 = still running and healthy: call wait again; 124 = STUCK: a finding, do NOT loop). A test that talks to a really SHARED service adds the wrapper's shared switch and runs alone. For the baseline use the tree hash of origin/main so the cache applies.
- No home-made nohup/setsid, no hand-written wait loop (until ... sleep), no Monitor on a test: the wrapper carries the lock, the hard timeout, the heartbeat and the bounded wait.
- NO FULL SUITE in a lot, at any step. List the embedding tests the lot touched, or gave new mutants to, in full_suite_queue: the orchestrator plays them outside the lot. The "never twice on an unchanged tree" rule is MECHANICAL: the wrapper cache (key = git write-tree + command) returns the result already measured; do NOT add a no-cache switch "to be sure".
- Neighbour tests (outside the lot): fast mode once; if their mutants target a file of the lot, add them to full_suite_queue.
- A test without embedded mutants is fast: run it normally.
- A test that embeds mutants and is launched without child mode or filter, and without BENCH_FULL_SUITE=1, refuses in about a second (rc 2): that is intended, switch to fast mode. BENCH_FULL_SUITE=1 is for the orchestrator's queue ONLY, never for an agent of the lot.
- Embedded mutants are launched through the project's shared parallel launcher, never by a hand-written loop that runs them one by one.`
}
const BUDGET = budgetFor(null)
const FILES = Array.isArray(args.files) && args.files.length ? args.files.join(' ') : '(see the plan)'

phase('Triage')
// Pure decision: the orchestrator knows the plan, so it passes args.decision (+ args.answers): no triage agent.
function triageFromArgs(a) {
  if (!a || !['solo', 'mutation', 'full'].includes(a.decision)) return null
  return { decision: a.decision, answers: Array.isArray(a.answers) ? a.answers : [], source: 'orchestrator' }
}
let triage = triageFromArgs(args)
if (!triage) triage = await agent(
  `Apply this grid to the plan below without reading any file. For each question answer yes/no plus one sentence taken from the plan.
Q1 does the lot touch 3 or more domains (storage, UI, access control, derived data, scheduled jobs)?
Q2 would a mistake be SILENT (a quiet permission denial, a silent downgrade, shifted ranking, wrong but self-consistent data, an error only at run time)?
Q3 can it be split into disjoint pieces with no imposed order?
Q4 does it sweep many files for few decisions?
Q5 does it touch production (migration, deploy, shared data)?
Decision: no yes among Q1-Q4 => "solo"; Q2 without Q1 or Q3 => "mutation"; (Q1 or Q3) and Q2 => "full"; Q1/Q3/Q4 without Q2 => "solo". Q5 only adds a human stop.

PLAN:
${PLAN}`,
  { label: 'triage', phase: 'Triage', effort: 'low', schema: {
    type: 'object',
    properties: {
      answers: { type: 'array', items: { type: 'object', properties: { q: { type: 'string' }, yes: { type: 'boolean' }, why: { type: 'string' } }, required: ['q', 'yes', 'why'] } },
      decision: { type: 'string', enum: ['solo', 'mutation', 'full'] },
    },
    required: ['answers', 'decision'],
  } })
log(`Triage: ${triage.decision}${triage.source ? ' (given by the orchestrator, no agent)' : ''}`)

// Pure decision: triage decision -> which verifiers run. solo => early return, no verifier;
// anything else => mutation + one merged reviewer.
function reviewPlan(decision) {
  if (decision === 'solo') return { early: true, keys: [] }
  return { early: false, keys: ['mutation', 'review'] }
}

// Pure decision: does the single fix round run? Only when a synthesis exists, it did not say 'reject',
// and at least one confirmed finding is BLOCKING or PROMOTED. Measured on a real project: starting the
// round for every finding ran it in 97% of the lots, and 99 of those had no blocking defect at all
// (22.9 h of fix and re-check for nothing); but fixing only the blockings sent the findings tied to a
// plan criterion into a second, manual round (about 12 min a lot). So the round is bound to the CRITERION
// of the plan, never to the severity alone, and the promotion is decided HERE, never on the verifier's word.
// A should-fix is promoted when it is not a `decision` and:
//   - its `plan_ref` is `C<n>` and `C<n>` is written in the plan (word boundary, upper-cased), on a file
//     the build staged or under tests/; or
//   - its `plan_ref` is `trace`, its kind is `lecture`, its claim mentions a message / trace / audit /
//     journal / log, on a staged code file that is not .md or .css.
// A round that does run handles ALL the blocking and promoted findings (tests included). A blocking
// finding limited to tests/ also starts the round. Whatever is not fixed or not confirmed keeps the
// verdict 'needs_fixes'. ADJUST the extensions and the criterion pattern to your layout.
// rel() strips a leading ./ and the absolute worktree prefix, so a verifier's path compares with `staged`.
const rel = (x, b) => { const w = b && b.worktree ? String(b.worktree).replace(/\/+$/, '') + '/' : '', t = String(x || '').replace(/^\.\//, ''); return w && t.startsWith(w) ? t.slice(w.length) : t }
function promoted(f, b) {
  if (!f || f.severity !== 'should-fix' || f.kind === 'decision') return false
  const p = rel(f.file, b), r = String(f.plan_ref || '').toUpperCase()
  const inBuild = (Array.isArray(b && b.staged) ? b.staged : []).some(x => rel(x, b) === p) || TEST_DIR_RE.test(p)
  if (/^C\d+$/.test(r)) return new RegExp(`\\b${r}\\b`).test(PLAN) && inBuild
  return r === 'TRACE' && f.kind === 'lecture' && /\b(message|trace|audit|journal|log)/i.test(String(f.claim || '')) && inBuild && !/\.(md|css)$/i.test(p)
}
function fixPlan(synthesis) {
  const confirmed = synthesis && Array.isArray(synthesis.confirmed) ? synthesis.confirmed : []
  const run = !!synthesis && synthesis.verdict !== 'reject' && confirmed.some(f => f.severity === 'blocking' || f.promoted === true)
  return { run, findings: run ? confirmed : [] }
}

// Pure decision: set the findings that are neither blocking nor promoted aside (the `to_triage` list returned
// to the orchestrator: no fixer, no effect on the verdict). The verdict becomes 'ready' only if it was
// 'needs_fixes' ONLY because of them: a missing verifier (`incomplete`) or red build gates leave it unchanged.
function deferMinor(synthesis, complete, build) {
  const all = synthesis && Array.isArray(synthesis.confirmed) ? synthesis.confirmed : []
  if (!synthesis || synthesis.verdict === 'reject') return { synthesis, minor: [] }
  const hit = f => f.severity === 'blocking' || promoted(f, build)
  const confirmed = all.filter(hit).map(f => f.severity === 'blocking' ? f : { ...f, promoted: true }), minor = all.filter(f => !hit(f))
  const gatesOk = !!build && build.gates_after_last_edit === true && build.precommit_rc === 0 && build.lint_rc === 0
  const ready = synthesis.verdict === 'needs_fixes' && confirmed.length === 0 && minor.length > 0 && complete === true && gatesOk
  return { synthesis: { ...synthesis, confirmed, verdict: ready ? 'ready' : synthesis.verdict }, minor }
}

// Result returned to the orchestrator: LIGHT (no large nested object). The detail of each agent stays in the run journal.
function oneLine(x, n) {
  const t = String(x == null ? '' : x).replace(/\s+/g, ' ').trim()
  return t.length > n ? t.slice(0, n - 1) + '...' : t
}
// Finding contract. kind absent => 'mutation' (compatible with reports that predate the field).
const kindOf = f => (f && ['mutation', 'lecture', 'decision'].includes(f.kind)) ? f.kind : 'mutation'
const TEXT_FILE = /\.(md|css|txt|tsv)$/i
const TEXT_CLAIM = /\b(comment|docblock|label|punctuation|typo\w*|documentation|doc|meta|CSS|text|wording|spelling)\b/i
// A complete executable command (a sed/perl mutation with its file, a patch, a test through the wrapper or interpreter + script): a lone word ("diff", "sed") is not enough.
const HAS_SCRIPT = new RegExp('\\bsed\\s+(?:-\\S+\\s+)*([\'"])s.+?\\1\\s+\\S+|\\bpatch\\s+(?:-\\S+\\s+)+\\S+|\\bpatch\\s+\\S+\\s*<|\\bperl\\s+-\\S*[ip]\\S*\\s+([\'"]).+?\\2\\s+\\S+|' + TEST_WRAPPER.replace(/[.*+?^${}()|[\]\\\/]/g, '\\$&') + '\\s+(?:run|start)\\b|\\b(?:php|node|bash|python3?)\\s+[\\w.\\/-]+\\.(?:php|mjs|js|sh|py)\\b')
// A `mutation` finding without a replayable script: reclassified `lecture` when it is about text, else kept and marked no_script.
function normalizeFinding(f) {
  const k = kindOf(f)
  const out = { ...f, kind: k }
  if (k === 'mutation' && !(typeof f.evidence === 'string' && HAS_SCRIPT.test(f.evidence))) {
    if (TEXT_FILE.test(String(f.file || '')) || TEXT_CLAIM.test(String(f.claim || ''))) {
      out.kind = 'lecture'
      out.reclassed = 'mutation without a script on text => lecture'
      if (!out.check) out.check = 'to build: a grep/sed -n whose output proves the fix'
    } else out.no_script = true
  }
  return out
}
// Splits a confirmed list: actionable (mutation/lecture, normalized) vs decisions (never sent to the fixer).
function splitConfirmed(list) {
  const all = (Array.isArray(list) ? list : []).map(normalizeFinding)
  return { actionable: all.filter(f => f.kind !== 'decision'), decisions: all.filter(f => f.kind === 'decision') }
}
const decisionLine = f => oneLine(`${f.file}${Number.isInteger(f.line) ? ':' + f.line : ''} - ${f.claim}`, 200)
// A re-check item is ok according to its kind (absent => mutation).
const checkOk = c => !!c && (kindOf(c) === 'lecture' ? c.lecture_ok === true : c.mutation_red === true)
// The kind that is judged is the CONFIRMED finding's, never the one the re-checker declares: each actionable finding is paired
// with a check (by claim, then by index); a mutation needs mutation_red, a lecture needs lecture_ok. A finding with no paired
// check fails. An unpaired check is judged on its own kind.
function judgeChecks(synthesis, checks) {
  const acts = splitConfirmed(synthesis && synthesis.confirmed).actionable
  const used = new Set()
  const pair = new Array(acts.length).fill(-1)
  acts.forEach((f, i) => { const j = checks.findIndex((c, k) => !used.has(k) && c && c.claim === f.claim); if (j >= 0) { used.add(j); pair[i] = j } })
  acts.forEach((f, i) => { if (pair[i] < 0 && i < checks.length && !used.has(i)) { used.add(i); pair[i] = i } })
  for (let i = 0; i < acts.length; i++) {
    const c = pair[i] >= 0 ? checks[pair[i]] : null
    if (!c) return false
    if (!(acts[i].kind === 'lecture' ? c.lecture_ok === true : c.mutation_red === true)) return false
  }
  return checks.every((c, k) => used.has(k) || checkOk(c))
}
// Files the fix agent may touch: what the build staged, plus the test files a confirmed finding names.
function allowedFiles(buildStaged, findings, build) {
  const set = new Set(Array.isArray(buildStaged) ? buildStaged : [])
  for (const f of (Array.isArray(findings) ? findings : [])) {
    const p = rel(f && f.file, build)
    if (TEST_DIR_RE.test(p)) set.add(p)
  }
  return [...set]
}

// Pure check: files of `after` that are absent from `before`. Empty = a subset, as expected.
function outsideStaged(after, before) {
  const known = new Set(Array.isArray(before) ? before : [])
  return (Array.isArray(after) ? after : []).filter(f => !known.has(f))
}

// Pure check of the fix round, measured by the re-checker against what the fix agent REPORTED.
// Returns a list of problems; empty = OK.
function fixIntegrity(fix, recheck, buildStaged) {
  const problems = []
  if (!fix || !recheck) return ['fix or re-check report missing']
  const stray = outsideStaged(recheck.staged_measured, buildStaged)
  if (stray.length) problems.push(`measured index has file(s) outside the build: ${stray.join(', ')}`)
  if (recheck.tree_measured !== fix.tree_after) problems.push(`the index moved after the fix agent reported (measured tree ${recheck.tree_measured} != tree_after ${fix.tree_after})`)
  const nFixed = Array.isArray(fix.fixed) ? fix.fixed.length : 0
  if (nFixed > 0 && recheck.tree_measured === fix.tree_before) problems.push(`the fix agent claims ${nFixed} fix(es) but the worktree did not change (its edits went elsewhere)`)
  return problems
}

// Tests with embedded mutants touched by the lot, as reported by every agent, without duplicates.
function fullSuiteQueue(r) {
  const lists = [r.build, r.recheck, ...(Array.isArray(r.reviews) ? r.reviews : [])].map(x => x && Array.isArray(x.full_suite_queue) ? x.full_suite_queue : [])
  return [...new Set(lists.flat().map(x => String(x).trim()).filter(Boolean))]
}

// LIGHT result: at most a few findings, one line each; the detail of every agent stays in the run journal.
function lightResult(r) {
  const confirmed = r.synthesis && Array.isArray(r.synthesis.confirmed) ? r.synthesis.confirmed : []
  const out = {
    final_verdict: r.final_verdict || null,
    decision: r.triage ? r.triage.decision : null,
    worktree: r.build ? r.build.worktree : null,
    staged: r.build && Array.isArray(r.build.staged) ? r.build.staged : [],
    to_triage: (Array.isArray(r.minor) ? r.minor : []).map(f => oneLine(`${f.severity} ${f.file}${Number.isInteger(f.line) ? ':' + f.line : ''} - ${f.claim}`, 200)),
    findings: confirmed.map(f => oneLine(`${f.severity} ${f.file}${Number.isInteger(f.line) ? ':' + f.line : ''} - ${f.claim}`, 200)),
  }
  out.full_suite_queue = fullSuiteQueue(r)
  if (r.fix) {
    out.fixed = (r.fix.fixed || []).map(x => oneLine(`${x.file} - ${x.claim}`, 200))
    out.not_fixed = (r.fix.not_fixed || []).map(x => oneLine(`${x.claim} - ${x.why}`, 200))
  }
  if (r.recheck) {
    const checks = Array.isArray(r.recheck.checks) ? r.recheck.checks : []
    out.recheck = {
      checks_ok: `${checks.filter(checkOk).length}/${checks.length}`,
      no_regression: r.recheck.no_regression,
      regressions: (r.recheck.regressions || []).map(x => oneLine(x, 200)),
    }
  }
  const gate = x => x ? { lint_rc: x.lint_rc, precommit_rc: x.precommit_rc, gates_after_last_edit: x.gates_after_last_edit } : null
  if (r.build) {
    out.gates = { build: gate(r.build) }
    if (r.fix) out.gates.fix = gate(r.fix)
    out.deviations = (Array.isArray(r.build.deviations) ? r.build.deviations : []).map(x => oneLine(x, 200))
  }
  if (r.synthesis) {
    out.report = oneLine(r.synthesis.report, 500)
    out.missed_by_builder = (Array.isArray(r.synthesis.missed_by_builder) ? r.synthesis.missed_by_builder : []).map(x => oneLine(typeof x === 'string' ? x : JSON.stringify(x), 200))
  }
  const pre = [...new Set([...(r.reviews || []).flatMap(x => x.preexisting_red || []), ...(r.recheck && r.recheck.preexisting_red ? r.recheck.preexisting_red : [])])]
  out.preexisting_red = pre.map(x => oneLine(x, 200))
  out.decisions = (Array.isArray(r.decisions) ? r.decisions : []).map(x => oneLine(x, 200))
  out.fix_escalated = r.fix_escalated || null
  out.fix_integrity = (r.fix_integrity || []).map(x => oneLine(x, 200))
  out.detail = 'The full detail of each agent (evidence, benches, checks_run) is in the run journal (journal.jsonl, one result line per agent; the path is in the Workflow notification).'
  if (r.error) out.error = r.error
  return out
}

const plan = reviewPlan(triage.decision)
log(`Verifiers: ${plan.early ? 'solo, no verifier' : plan.keys.join('+')}`)

phase('Build')
const build = await agent(
  `You build the lot ${LOT} in the isolated git worktree you run in (your current directory). Before editing, load any skill the plan names.

Hard constraints:
- You COMMIT nothing, push nothing, deploy nothing; no shared database or remote host is touched; a migration in the plan stays a draft and is not applied.
- You modify only the files of the plan: ${FILES}.
- Every exit code is read OUTSIDE a pipe: cmd > file 2>&1; echo "rc=$?", then read the file.
- Re-measure line numbers in YOUR worktree before editing.
- If the plan asks for a test: run it against the origin/main version first (git show origin/main:<file> into your scratch directory; copy the whole folder if the file has relative imports); it must FAIL where the defect exists. Then run it against your candidate; it must pass.
- You NEVER run the full suite of a test that embeds mutants: list it in full_suite_queue. If the plan asks you to ADD mutants to a test, run them with the filter (fast mode).
${BUDGET}
- AFTER your LAST edit, and not before: run the project's linters on every file you touched, stage the exact files (git add <files>, never a blanket add), then run the project's pre-commit hook and read its exit code. If you touch a file afterwards, run both again.

PLAN (authoritative):
${PLAN}

Report the absolute worktree path, the exact list of staged files (git diff --cached --name-only), the exact command of each test, the baseline/candidate exit codes, the linter and pre-commit exit codes (run after the last edit), every deviation from the plan with its reason, and full_suite_queue = the tests with embedded mutants that the lot touched or gave new mutants to (empty otherwise).`,
  { label: `build:${LOT}`, phase: 'Build', model: 'sonnet', isolation: 'worktree', schema: {
    type: 'object',
    properties: {
      worktree: { type: 'string' },
      staged: { type: 'array', items: { type: 'string' } },
      benches: { type: 'array', items: { type: 'object', properties: {
        cmd: { type: 'string' }, baseline_rc: { type: 'integer' }, candidate_rc: { type: 'integer' }, excerpt: { type: 'string' },
      }, required: ['cmd', 'baseline_rc', 'candidate_rc', 'excerpt'] } },
      lint_rc: { type: 'integer' },
      precommit_rc: { type: 'integer' },
      gates_after_last_edit: { type: 'boolean' },
      deviations: { type: 'array', items: { type: 'string' } },
      full_suite_queue: { type: 'array', items: { type: 'string' } },
    },
    required: ['worktree', 'staged', 'benches', 'lint_rc', 'precommit_rc', 'gates_after_last_edit', 'deviations', 'full_suite_queue'],
  } })
if (!build) return { triage, build: null, error: 'build agent died - nothing to verify' }
log(`Build: ${build.worktree}; ${build.staged.length} file(s); pre-commit rc=${build.precommit_rc}; gates after last edit: ${build.gates_after_last_edit}`)

if (plan.early) {
  log('Triage solo: no verifier run - the orchestrator reads the diff itself')
  return lightResult({ triage, build, reviews: [], synthesis: null })
}

phase('Verify')
const RUN_ID = (String(build.worktree || '').match(/\/worktrees\/(wf_[0-9a-f]+-[0-9a-f]+)-\d+$/) || [])[1] || null
const BUDGET_V = budgetFor(RUN_ID)
const FINDINGS = {
  type: 'object',
  properties: {
    checks_run: { type: 'array', items: { type: 'string' } },
    preexisting_red: { type: 'array', items: { type: 'string' } },
    full_suite_queue: { type: 'array', items: { type: 'string' } },
    findings: { type: 'array', items: { type: 'object', properties: {
      kind: { type: 'string', enum: ['mutation', 'lecture', 'decision'] },
      severity: { type: 'string', enum: ['blocking', 'should-fix', 'nit'] },
      file: { type: 'string' }, line: { type: 'integer' },
      claim: { type: 'string' }, evidence: { type: 'string' },
      check: { type: 'string' }, plan_ref: { type: 'string' },
    }, required: ['kind', 'severity', 'file', 'claim', 'evidence'] } },
  },
  required: ['checks_run', 'findings', 'full_suite_queue'],
}
const KINDS = `FINDING TYPE (the REQUIRED field \`kind\`):
- mutation: a defect of BEHAVIOUR (the test stays green although a rule is violated). \`evidence\` MUST hold a REPLAYABLE script: the exact sed/patch command applied to a copy, the test command (through \`${TEST_WRAPPER} run -- ...\`) and the expected rc. Without a script the finding is reclassified as a lecture (text) or marked no_script.
- lecture: text, comment, docblock, label, doc, CSS, punctuation, meta - NO playable mutation. \`evidence\` MUST hold a grep / sed -n command whose output proves the defect, and \`check\` the command that will prove the fix.
- decision: a CHOICE that is not the builder's (outside the plan, a product decision). It does NOT go to the fixer; it goes back to the orchestrator and does not fail the verdict.
SEVERITY (fixed automatically: a blocking finding, or a should-fix with a plan_ref; the others are listed for the orchestrator): blocking = a defect of BEHAVIOUR in the delivered code (money, access, lost data, fatal error, a plan criterion not met, a regression), with \`file\` = the code file at fault; should-fix = a gap in a test, text, robustness with no visible effect, with `plan_ref` = `C<n>` of the plan criterion it violates (as written in the plan) or `trace` (a wrong message / audit trace, in a code file), otherwise leave plan_ref absent; nit = the rest. Do not inflate a should-fix; do not play down a defect a user or the accountant would see.
Never call a defect on a comment or a label a "mutation": none can be played, the judge is the grep.`
const COMMON = `You are an INDEPENDENT, READ-ONLY verifier of a lot built by another agent in the worktree ${build.worktree}. Always compare to origin/main. You modify no file of the worktree or of the main repository: copies and scripts go in your scratch directory. No access to shared databases or remote hosts. Exit codes are read outside pipes. You do NOT run the project's pre-commit hook: the builder and the fix agent run it after their last edit, and git runs it again at the real commit. Do not trust the builder's report; measure. A finding is a proof (command + output, or file:line). If everything holds, return no findings and the list of checks you ran.

Builder's report: ${JSON.stringify({ staged: build.staged, benches: build.benches, deviations: build.deviations })}

${KINDS}

PLAN:
${PLAN}`

const VERIFIERS = [{ key: 'mutation', prompt: `${COMMON}

Angle: MUTATION. A green test proves nothing until it has seen the defect it guards go red.
${BUDGET_V}
You run NO full suite: full_suite_queue = the tests with embedded mutants the lot touched or gave new mutants to.
1. Re-run each test yourself IN FAST MODE against origin/main and against the candidate; confirm the announced exit codes. A needle of an existing mutant that is present 0 times, or more than once, in the candidate is a finding.
2. For EACH criterion of the plan and each behaviour rule of the added code, make in your scratch directory a MUTATED COPY of the candidate that violates that rule - first the original defect the lot fixes - and re-run the test on it in child mode (the test on your mutated copy, without its own embedded mutants; never the full suite). Aim for 4 to 8 targeted mutations, not noise. A test that is red the same way on origin/main goes in preexisting_red, not in findings; a real regression is a finding.
3. Any mutation that leaves the test green is a finding (should-fix with the `plan_ref` C<n> of the violated criterion; blocking if it is the original defect), with the exact mutation (sed or diff) and the output.
4. Also read the test: tautologies, an empty set compared to an empty set, inclusion checked in one direction only, a missing function that is a fatal error instead of a failure.` }]

if (plan.keys.includes('review')) VERIFIERS.push({ key: 'review', prompt: `${COMMON}

Angle: merged REVIEW.
- Scope: git diff origin/main touches only the files and hunks of the plan; nothing out of scope.
- Identical behaviour where the plan requires it: write YOUR OWN small comparison script (not the builder's test) between origin/main and the candidate.
- Collisions: any new global name (function, constant, class) is defined once across the worktree.
- Safety: output is escaped, handlers keep their authorization and input checks, allow-lists are neither moved nor weakened.
- Data access, if any: parameters are bound once per statement, no silent truncation, aggregates are not cut by a LIMIT.` })

const reviews = (await parallel(VERIFIERS.map(v => () =>
  agent(v.prompt, { label: `verify:${v.key}`, phase: 'Verify', schema: FINDINGS })
    .then(r => r && ({ verifier: v.key, ...r }))
))).filter(Boolean)
const nFind = reviews.reduce((n, r) => n + r.findings.length, 0)
log(`Verification: ${reviews.length} report(s), ${nFind} finding(s)`)

phase('Synthesis')
let synthesis = await agent(
  `Synthesis of the lot ${LOT}, READ-ONLY (no edit, no commit).
Builder: ${JSON.stringify(build, null, 2)}
Verifiers: ${JSON.stringify(reviews, null, 2)}

De-duplicate (keep a `plan_ref` when merging). Re-verify YOURSELF each blocking / should-fix finding in ${build.worktree} (one command is enough): confirmed / refuted.
Return the structured result:
- verdict: 'ready' (nothing to fix) | 'needs_fixes' | 'reject';
- confirmed: each re-checked finding with kind (mutation | lecture | decision, kept from the verifier), severity (blocking | should-fix), file, line if known, plan_ref if the verifier gave one (kept as is), claim, evidence, fix, and check for a lecture. For kind mutation, evidence MUST contain the exact mutation (sed command or diff) so it can be re-applied later; for kind lecture, the grep/sed -n command and its output, and check = the command that will prove the fix; a decision stays a decision (it will not go to the fixer);
- refuted: one line each;
- missed_by_builder: what the builder had missed (absent from its deviations) - that is the measure of what the workflow reported;
- report: short text for the orchestrator: verdict, confirmed findings (file:line + proposed fix), refuted ones, what the builder missed; if gates_after_last_edit is false, say so first. End the report with this list, unchanged except steps 2 and 6:
1. read git diff origin/main in the worktree yourself;
2. RESIDUAL fixes only (the automatic fix round handles only the BLOCKING and promoted findings; the others are in to_triage, to fix or to set aside in one line - see fix / recheck in the result); re-run tests IN FAST MODE, linters and the pre-commit hook AFTER the last edit (never the full suite: put full_suite_queue in your queue, and play the touched tests before a deploy);
3. commit the exact files in the worktree, rebase on origin/main, push (exit codes read outside pipes);
4. deploy or apply migrations only per the project's own procedure;
5. close the claim;
6. report back to the PM agent IN THE BACKGROUND, AFTER the deploy verification result has been read (or after the push if nothing is deployed) - never during the deploy, it would record "pushed" instead of the state reached; do not end the session or commit the PM's files before its answer; then commit only the paths it names, after reading each hunk.`,
  { label: 'synthesis', phase: 'Synthesis', schema: {
    type: 'object',
    properties: {
      verdict: { type: 'string', enum: ['ready', 'needs_fixes', 'reject'] },
      confirmed: { type: 'array', items: { type: 'object', properties: {
        kind: { type: 'string', enum: ['mutation', 'lecture', 'decision'] },
        severity: { type: 'string', enum: ['blocking', 'should-fix'] },
        file: { type: 'string' }, line: { type: 'integer' },
        claim: { type: 'string' }, evidence: { type: 'string' }, fix: { type: 'string' },
        check: { type: 'string' }, plan_ref: { type: 'string' },
      }, required: ['kind', 'severity', 'file', 'claim', 'evidence', 'fix'] } },
      refuted: { type: 'array', items: { type: 'string' } },
      missed_by_builder: { type: 'array', items: { type: 'string' } },
      report: { type: 'string' },
    },
    required: ['verdict', 'confirmed', 'refuted', 'missed_by_builder', 'report'],
  } })

// Normalize the finding contract in plain JS: reclassify a mutation with no script on text, set the decisions aside.
let decisions = []
if (synthesis) {
  const sp = splitConfirmed(synthesis.confirmed)
  const onlyDecisions = synthesis.verdict === 'needs_fixes' && sp.actionable.length === 0 && sp.decisions.length > 0
  synthesis = { ...synthesis, confirmed: sp.actionable, decisions: sp.decisions.map(decisionLine), verdict: onlyDecisions ? 'ready' : synthesis.verdict }
  decisions = synthesis.decisions
  if (decisions.length) log(`Decisions for the orchestrator (not sent to the fixer, no effect on the verdict): ${decisions.length}`)
}

// Findings neither blocking nor promoted: listed for the orchestrator, never sent to the fixer.
const incomplete = reviews.length < plan.keys.length
if (incomplete) log(`Verification INCOMPLETE: ${reviews.length}/${plan.keys.length} report(s), a verifier died: the verdict cannot be 'ready'`)
const dm = deferMinor(synthesis, !incomplete, build)
synthesis = dm.synthesis
const minor = dm.minor
if (minor.length) log(`To triage by the orchestrator (not blocking, not promoted, not sent to the fixer, no effect on the verdict): ${minor.length}`)

// One bounded fix round. It never runs twice: whatever is left goes back as needs_fixes.
const fp = fixPlan(synthesis)
let fix = null
let recheck = null
let escalated = null
let integrity = []
if (!fp.run) {
  log(`Fix: not run (${!synthesis ? 'no synthesis' : synthesis.verdict === 'reject' ? 'verdict reject' : '0 blocking or promoted finding confirmed'})`)
} else {
  phase('Fix')
  const WT = build.worktree
  const ALLOWED = allowedFiles(build.staged, fp.findings, build)
  log(`Fix: one Sonnet round on ${fp.findings.length} confirmed finding(s) in ${WT}`)
  // No isolation here: isolation 'worktree' would create a NEW worktree. The agent works
  // in the build worktree by absolute path, so the guard below is a hard one.
  fix = await agent(
    `You fix confirmed findings in the existing worktree ${WT}. Your current directory is a SHARED tree where other sessions work, so:
- EVERY Bash command starts with cd "${WT}" && ; every Edit/Write uses an absolute path starting with ${WT}/.
- BEFORE any edit run: cd "${WT}" && test "$(git rev-parse --show-toplevel)" = "${WT}"; echo rc=$?  If rc is not 0, edit NOTHING, set toplevel_ok=false and a non-empty error.
- Right after that guard, BEFORE any edit: cd "${WT}" && git write-tree > f 2>&1; echo rc=$?  and report the hash read from f as tree_before.
- Modify only these files: ${JSON.stringify(ALLOWED)} = the files the build staged, plus the test files a confirmed finding NAMES (a neighbouring test the lot broke, or that the finding targets: you MAY fix it, then git add that exact file). Any other test file stays forbidden. Create no new file.
- Fix each confirmed finding below. By kind: mutation => the exact mutation is in evidence, your fix must make the test go RED under it (a no_script finding: build the mutation first, add the assertion that turns it red); lecture => the check command must prove the fix (e.g. a grep -c that returns 0). Decision findings are NOT passed to you. A finding you cannot fix goes in not_fixed with the reason. You NEVER run the full suite of a test that embeds mutants (it goes to the orchestrator's queue).
${BUDGET_V}
- AFTER your LAST edit, and not before: re-run EVERY test of this list IN FAST MODE (child mode, plus the mutants you add or that the finding targets, via the filter) against the candidate (exact commands): ${JSON.stringify(build.benches.map(b => b.cmd))}; run the project's linters on each touched file; stage the exact files (git add <files>, never a blanket add); run the project's pre-commit hook. Then report staged (git diff --cached --name-only, re-read after your last add) and tree_after (cd "${WT}" && git write-tree, run after that last add). Every exit code is read OUTSIDE a pipe (cmd > file 2>&1; echo "rc=$?").
- Commit nothing, push nothing, deploy nothing, touch no shared database or remote host.

CONFIRMED FINDINGS (JSON):
${JSON.stringify(fp.findings, null, 2)}

PLAN (context):
${PLAN}`,
    { label: `fix:${LOT}`, phase: 'Fix', model: 'sonnet', schema: {
      type: 'object',
      properties: {
        toplevel_ok: { type: 'boolean' },
        error: { type: 'string' },
        fixed: { type: 'array', items: { type: 'object', properties: { file: { type: 'string' }, claim: { type: 'string' }, change: { type: 'string' } }, required: ['file', 'claim', 'change'] } },
        not_fixed: { type: 'array', items: { type: 'object', properties: { claim: { type: 'string' }, why: { type: 'string' } }, required: ['claim', 'why'] } },
        staged: { type: 'array', items: { type: 'string' } },
        benches: { type: 'array', items: { type: 'object', properties: { cmd: { type: 'string' }, rc: { type: 'integer' } }, required: ['cmd', 'rc'] } },
        lint_rc: { type: 'integer' },
        precommit_rc: { type: 'integer' },
        gates_after_last_edit: { type: 'boolean' },
        tree_before: { type: 'string' },
        tree_after: { type: 'string' },
      },
      required: ['toplevel_ok', 'error', 'fixed', 'not_fixed', 'staged', 'benches', 'lint_rc', 'precommit_rc', 'gates_after_last_edit', 'tree_before', 'tree_after'],
    } })
  const stray = fix ? outsideStaged(fix.staged, ALLOWED) : []
  if (!fix) escalated = 'fix agent died'
  else if (fix.error) escalated = `fix agent error: ${fix.error}`
  else if (!fix.toplevel_ok) escalated = 'fix agent refused: git toplevel is not the build worktree'
  else if (stray.length) escalated = `fix staged file(s) outside the build and the cited test files: ${stray.join(', ')}`
  if (escalated) {
    log(`Fix escalated, no re-check: ${escalated}`)
  } else {
    recheck = await agent(
      `${COMMON}

Angle: RE-CHECK of the single fix round already applied in ${WT}. Fix report: ${JSON.stringify(fix)}
Findings that were confirmed: ${JSON.stringify(fp.findings)}
${BUDGET_V}
You run NO full suite: full_suite_queue = the tests with embedded mutants that the lot or the fix touched.
1. For EACH finding the fix report lists as fixed, by its kind (copy the kind into the check): mutation => re-apply, in a COPY in your scratch directory, the original mutation taken from its evidence; the test in child mode must now go RED (mutation_red = true only if you saw it go red; a no_script finding: build the equivalent mutation and say so in evidence). lecture => replay the finding's \`check\` command on the fixed worktree: lecture_ok = true only if its output proves the fix (no mutation to play for text).
2. Re-run the lot's tests IN FAST MODE (child mode, plus the mutants of the lot) against the fixed candidate: a fix can regress another criterion. no_regression = NO REGRESSION against origin/main: a test red on the candidate is replayed on origin/main; red there in the same way (same failures) it does not count: list it in preexisting_red; otherwise (green on origin/main, or not measured) it is a regression: list it in regressions and set no_regression = false.
3. MEASURE the worktree, do not trust the fix report (every command starts with cd, exit codes read outside a pipe):
   - staged_measured = git -C "${WT}" diff --cached --name-only (index against the worktree HEAD, which is how the build listed its staged files; if HEAD is not origin/main use git -C "${WT}" diff --cached origin/main --name-only instead, and say which one you chose);
   - tree_measured = git -C "${WT}" write-tree;
   - wt_changed = (tree_measured differs from ${JSON.stringify(fix.tree_before)}), an exact comparison with the fix agent's tree_before.`,
      { label: `recheck:${LOT}`, phase: 'Fix', schema: {
        type: 'object',
        properties: {
          checks: { type: 'array', items: { type: 'object', properties: { claim: { type: 'string' }, kind: { type: 'string', enum: ['mutation', 'lecture'] }, mutation_red: { type: 'boolean' }, lecture_ok: { type: 'boolean' }, evidence: { type: 'string' } }, required: ['claim', 'kind', 'evidence'] } },
          no_regression: { type: 'boolean' },
          full_suite_queue: { type: 'array', items: { type: 'string' } },
          preexisting_red: { type: 'array', items: { type: 'string' } },
          regressions: { type: 'array', items: { type: 'string' } },
          staged_measured: { type: 'array', items: { type: 'string' } },
          tree_measured: { type: 'string' },
          wt_changed: { type: 'boolean' },
        },
        required: ['checks', 'no_regression', 'full_suite_queue', 'regressions', 'staged_measured', 'tree_measured', 'wt_changed'],
      } })
    if (recheck) {
      integrity = fixIntegrity(fix, recheck, ALLOWED)
      for (const pb of integrity) log(`Fix integrity: ${pb}`)
    }
  }
}

// Final verdict: 'ready' only when the synthesis was ready with nothing confirmed, or the fix round ran, nothing escalated,
// nothing left unfixed, every confirmed finding judged on ITS OWN kind (judgeChecks), tests free of regressions in fast mode.
// An incomplete verification (a verifier died) is ALWAYS 'needs_fixes', even when the fix round succeeded.
let final_verdict = 'needs_fixes'
if (incomplete) final_verdict = 'needs_fixes'
else if (synthesis && synthesis.verdict === 'reject') final_verdict = 'reject'
else if (synthesis && synthesis.verdict === 'ready' && synthesis.confirmed.length === 0) final_verdict = 'ready'
else if (fp.run && !escalated && fix && recheck && fix.not_fixed.length === 0 &&
         fix.fixed.length > 0 && recheck.checks.length >= fix.fixed.length &&
         judgeChecks(synthesis, recheck.checks) && recheck.no_regression &&
         fix.gates_after_last_edit && integrity.length === 0) final_verdict = 'ready'
log(`Final verdict: ${final_verdict}${escalated ? ' (fix escalated: ' + escalated + ')' : ''}`)

return lightResult({ triage, build, reviews, synthesis, minor, decisions, fix, recheck, fix_escalated: escalated, fix_integrity: integrity, final_verdict })
