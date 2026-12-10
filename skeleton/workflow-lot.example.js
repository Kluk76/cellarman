// workflow-lot.example.js - an OPT-IN example of a Claude Code Workflow script for one
// "lot" of work (a unit your PM agent has already planned). It is an example, not kit
// code: init.sh does not install it. To adopt it, copy it to .claude/workflows/lot.js
// and adjust the three things marked ADJUST below.
//
// The design it keeps, in order:
//   1. a triage grid over the plan (no file is read) -> solo | mutation | full
//   2. the graph is asked whether a file of the lot is "hot" (many dependents)
//   3. the build runs in an isolated git worktree and COMMITS NOTHING
//   4. a mutation verifier ALWAYS runs (unless triage said solo and nothing is hot):
//      a green test proves nothing until it has been seen to fail on the defect it guards
//   5. a second, read-only reviewer is added when triage says so, OR when a file of the
//      lot is hot in the graph, OR when the graph measured nothing (default = add it)
//   6. a synthesis re-checks every finding itself and returns a structured verdict
//   7. ONE bounded fix round: a Sonnet agent fixes the confirmed findings in the SAME
//      worktree, then a read-only agent re-applies each original mutation (it must now
//      go red) and runs the full test suite once on the final code. Never a second round;
//      what is left comes back as needs_fixes. The workflow STOPS before any commit.
//
// TEST BUDGET (the BUDGET constant below, injected in every prompt that runs a test): a test
// that EMBEDS its own mutants reruns the whole test once per mutant (100+ runs, 25-60
// minutes). Measured on the origin project: one lot of 134 changed lines ran that full suite
// 5 times (builder twice, mutation verifier, fix agent, re-check) = 3.5 hours. Cut the
// DUPLICATE runs, never the verification: every step runs in FAST mode (real code only, plus
// the mutants the lot touches); the FULL suite runs once on the final code, in the mutation
// verifier, and once more in the re-check only if a fix round happened (2 at most).
//
// ADJUST 1: KIT is where the kit is installed (init.sh puts it at claude-brain/pm-kit).
// ADJUST 2: PROFILE is your profile (init.sh writes claude-brain/pm-kit/profiles/<name>.conf).
// ADJUST 3: the build and verifier prompts say "the project's linters and pre-commit
//           hook"; name your real commands there if you want them run verbatim.
//
// This file is NOT executed by the kit's test suite; only its decision logic was
// checked by hand (see CHANGELOG 0.4.1 and 0.4.2). Treat the prompts as a starting point.
//
// args = { lot: 'short name', plan: '<the PM plan, pasted as is>', files?: ['src/a.ext', ...] }

export const meta = {
  name: 'lot',
  description: 'One planned lot: triage grid, build in an isolated worktree, mutation verifier, optional second reviewer, synthesis, one Sonnet fix round with a targeted mutation re-check; stops before commit',
  whenToUse: 'A lot already planned by the PM agent (plan pasted in args.plan), claim taken. Useful when a mistake would be SILENT (access, derived data, a file loaded everywhere). Not for styling or a one-line fix.',
  phases: [
    { title: 'Triage', detail: 'five-question grid -> solo / mutation / full; then the graph measures whether a file of the lot is hot (second reviewer too)' },
    { title: 'Build', detail: 'isolated worktree, tests in fast mode (never the full suite), project linters and pre-commit hook, no commit', model: 'sonnet' },
    { title: 'Verify', detail: 'mutation always, tests in fast mode, plus the full suite once on the candidate; one merged reviewer when risk or hot file' },
    { title: 'Synthesis', detail: 're-checked findings as structured data, verdict, what the builder missed' },
    { title: 'Fix', detail: 'one bounded Sonnet round in the same worktree, then mutation re-check and the full suite once on the final code', model: 'sonnet' },
  ],
}

// Speed: prefer SMALLER lots (a few files each) and run several runs of this workflow in parallel when their
// file lists do not overlap (distinct pending-migration names; finalize and commit them one after the other).
// Never lighten verification to save time. Never message an agent of a run that is still going: the harness
// starts a second copy of it that edits the same worktree. To change the plan, edit the plan file, or stop and relaunch.

if (!args || !args.plan) throw new Error('args.plan is required (the PM plan, pasted as is)')
const LOT = args.lot || 'lot'
const PLAN = args.plan
// Shared text injected in every prompt that runs a test (build, verifier, fix, re-check).
const BUDGET = `TEST BUDGET (applies to every step; cut duplicate runs, never the verification):
- A test that EMBEDS its own mutants (its code loops over mutated copies and reruns itself for each) is a "full suite": it reruns the whole test once per mutant (100+ runs, 25-60 minutes). Read its header to find its two switches: a child mode (the real code alone, no mutants: seconds) and a mutant filter (only the named mutants).
- FAST MODE (the default at every step) = the test in child mode on the candidate, plus ONLY the mutants the lot adds or whose mutation target (the "needle", the text a mutant rewrites) sits on a line the lot changed (use the filter). Before running, grep that the needle of every existing mutant aimed at a file of the lot is still present verbatim in the candidate: a vanished needle makes the full suite fail, so catch it here in seconds.
- FULL SUITE = only at the step charged with it (stated below), ONCE, on the final code of that step, detached (nohup setsid <cmd> > file 2>&1 &, then wait for its summary line), never two heavy suites in parallel. Do NOT rerun it "to be sure": if your tree (git write-tree) has the same hash as a tree whose full suite was already measured green, reuse that result and say so.
- Neighbour tests (outside the lot): fast mode once; full only if their mutants target a file of the lot.
- A test without embedded mutants is fast: run it normally.`
const FILES = Array.isArray(args.files) && args.files.length ? args.files.join(' ') : '(see the plan)'

// ADJUST 1 and 2
const KIT = 'claude-brain/pm-kit'
const PROFILE = 'claude-brain/pm-kit/profiles/example.conf'

phase('Triage')
const triage = await agent(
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
log(`Triage: ${triage.decision}`)

// Pure decision: triage x graph measurement -> which verifiers run.
// When the graph measured nothing, the default is to ADD the reviewer.
//   solo + hot file      => no early return, mutation only
//   solo + unmeasured    => early return, as without a graph
//   mutation + cold      => mutation; mutation + hot / unmeasured / no graph => mutation + review
//   full                 => mutation + review
function reviewPlan(decision, graph) {
  const hot = !!(graph && graph.measured && Array.isArray(graph.hot_files) && graph.hot_files.length)
  const unmeasured = !graph || !graph.measured || (Array.isArray(graph.unmeasured) && graph.unmeasured.length > 0)
  if (decision === 'solo') return hot ? { early: false, keys: ['mutation'], hot, unmeasured } : { early: true, keys: [], hot, unmeasured }
  if (decision === 'full') return { early: false, keys: ['mutation', 'review'], hot, unmeasured }
  return { early: false, keys: (hot || unmeasured) ? ['mutation', 'review'] : ['mutation'], hot, unmeasured }
}

// Pure decision: does the single fix round run? Only when a synthesis exists, it did not
// say 'reject', and at least one finding is confirmed. 0 confirmed => no fix agent.
function fixPlan(synthesis) {
  const confirmed = synthesis && Array.isArray(synthesis.confirmed) ? synthesis.confirmed : []
  const run = !!synthesis && synthesis.verdict !== 'reject' && confirmed.length > 0
  return { run, findings: run ? confirmed : [] }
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

let graph = null
if (triage.decision !== 'full' && Array.isArray(args.files) && args.files.length) {
  graph = await agent(
    `Measure whether a file of the lot is among the most depended-on files of the repository. You read NO source file.
1. Read N from the profile with a plain grep: grep '^PF_GRAPH_HOT_RANK_N=' ${PROFILE} (a file is hot when it is in the top N by in-degree).
2. Ranking: bash ${KIT}/kernel/graph.sh rank --top N > f 2>&1; echo rc=$? (one "in-degree<TAB>path" line per file, most depended-on first; the rank is the line number). Add --kind K if your profile has several edge kinds and one is the meaningful one.
3. For EACH file of the lot: bash ${KIT}/kernel/graph.sh summary <file> > f 2>&1; echo rc=$?. Every exit code is read OUTSIDE a pipe.
   rc 0 = measured: hot if it appears in the ranking (give rank and in_degree), else cold. rc 2, 3, 4 or 5 = NOT measured (put it in unmeasured with the rc and why).
   Files no extractor reads (tests, generated code, files of a kind the profile has no extractor for) are NOT measured by definition: list them as unmeasured without calling the graph.
4. measured = true only if at least one file was measured (rc 0). If rank itself exits non-zero, measured = false.
Files of the lot (args.files): ${args.files.join(' ')}`,
    { label: 'graph', phase: 'Triage', effort: 'low', schema: {
      type: 'object',
      properties: {
        measured: { type: 'boolean' },
        hot_files: { type: 'array', items: { type: 'object', properties: { file: { type: 'string' }, rank: { type: 'integer' }, in_degree: { type: 'integer' } }, required: ['file', 'rank', 'in_degree'] } },
        unmeasured: { type: 'array', items: { type: 'object', properties: { file: { type: 'string' }, rc: { type: 'integer' }, why: { type: 'string' } }, required: ['file', 'rc', 'why'] } },
      },
      required: ['measured', 'hot_files', 'unmeasured'],
    } })
}
const plan = reviewPlan(triage.decision, graph)
log(`Graph: ${graph ? (graph.measured ? 'measured' : 'nothing measured') : 'not measured (no files, or the agent died)'}; hot=${graph && graph.hot_files ? graph.hot_files.length : 0}; unmeasured=${graph && graph.unmeasured ? graph.unmeasured.length : 'all'} => ${plan.early ? 'solo, no verifier' : 'verifiers: ' + plan.keys.join('+')}`)

phase('Build')
const build = await agent(
  `You build the lot ${LOT} in the isolated git worktree you run in (your current directory). Before editing, load any skill the plan names.

Hard constraints:
- You COMMIT nothing, push nothing, deploy nothing; no shared database or remote host is touched; a migration in the plan stays a draft and is not applied.
- You modify only the files of the plan: ${FILES}.
- Every exit code is read OUTSIDE a pipe: cmd > file 2>&1; echo "rc=$?", then read the file.
- Re-measure line numbers in YOUR worktree before editing.
- If the plan asks for a test: run it against the origin/main version first (git show origin/main:<file> into your scratch directory; copy the whole folder if the file has relative imports); it must FAIL where the defect exists. Then run it against your candidate; it must pass.
- You NEVER run the full suite of a test that embeds mutants: the mutation verifier runs it once. If the plan asks you to ADD mutants to a test, run them with the filter (fast mode).
${BUDGET}
- AFTER your LAST edit, and not before: run the project's linters on every file you touched, stage the exact files (git add <files>, never a blanket add), then run the project's pre-commit hook and read its exit code. If you touch a file afterwards, run both again.

PLAN (authoritative):
${PLAN}

Report the absolute worktree path, the exact list of staged files (git diff --cached --name-only), the exact command of each test, the baseline/candidate exit codes, the linter and pre-commit exit codes (run after the last edit), and every deviation from the plan with its reason.`,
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
    },
    required: ['worktree', 'staged', 'benches', 'lint_rc', 'precommit_rc', 'gates_after_last_edit', 'deviations'],
  } })
if (!build) return { triage, graph, build: null, error: 'build agent died - nothing to verify' }
log(`Build: ${build.worktree}; ${build.staged.length} file(s); pre-commit rc=${build.precommit_rc}; gates after last edit: ${build.gates_after_last_edit}`)

if (plan.early) {
  log('Triage solo: no verifier run - the orchestrator reads the diff itself')
  return { triage, graph, build, reviews: [], synthesis: null }
}

phase('Verify')
const FINDINGS = {
  type: 'object',
  properties: {
    checks_run: { type: 'array', items: { type: 'string' } },
    findings: { type: 'array', items: { type: 'object', properties: {
      severity: { type: 'string', enum: ['blocking', 'should-fix', 'nit'] },
      file: { type: 'string' }, line: { type: 'integer' },
      claim: { type: 'string' }, evidence: { type: 'string' },
    }, required: ['severity', 'file', 'claim', 'evidence'] } },
  },
  required: ['checks_run', 'findings'],
}
const COMMON = `You are an INDEPENDENT, READ-ONLY verifier of a lot built by another agent in the worktree ${build.worktree}. Always compare to origin/main. You modify no file of the worktree or of the main repository: copies and scripts go in your scratch directory. No access to shared databases or remote hosts. Exit codes are read outside pipes. Do not trust the builder's report; measure. A finding is a proof (command + output, or file:line). If everything holds, return no findings and the list of checks you ran.

Builder's report: ${JSON.stringify({ staged: build.staged, benches: build.benches, deviations: build.deviations })}

PLAN:
${PLAN}`

const VERIFIERS = [{ key: 'mutation', prompt: `${COMMON}

Angle: MUTATION. A green test proves nothing until it has seen the defect it guards go red.
${BUDGET}
Step charged with the FULL SUITE: YOU, once, on the candidate as you receive it (if a fix round follows, the re-check runs its own on the final code).
1. Re-run each test yourself IN FAST MODE against origin/main and against the candidate; confirm the announced exit codes. Then start the full suite of the lot's tests ONCE on the candidate, detached, and craft your mutants while it runs; its failures are findings (including "needle present 0 times").
2. For EACH criterion of the plan and each behaviour rule of the added code, make in your scratch directory a MUTATED COPY of the candidate that violates that rule - first the original defect the lot fixes - and re-run the test on it in child mode (the test on your mutated copy, without its own embedded mutants; never the full suite). Aim for 4 to 8 targeted mutations, not noise.
3. Any mutation that leaves the test green is a finding (should-fix; blocking if it is the original defect), with the exact mutation (sed or diff) and the output.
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
const synthesis = await agent(
  `Synthesis of the lot ${LOT}, READ-ONLY (no edit, no commit).
Builder: ${JSON.stringify(build, null, 2)}
Verifiers: ${JSON.stringify(reviews, null, 2)}

De-duplicate. Re-verify YOURSELF each blocking / should-fix finding in ${build.worktree} (one command is enough): confirmed / refuted.
Return the structured result:
- verdict: 'ready' (nothing to fix) | 'needs_fixes' | 'reject';
- confirmed: each re-checked finding with severity (blocking | should-fix), file, line if known, claim, evidence, fix. When the finding comes from the mutation verifier, evidence MUST contain the exact mutation (sed command or diff) so it can be re-applied later;
- refuted: one line each;
- missed_by_builder: what the builder had missed (absent from its deviations) - that is the measure of what the workflow reported;
- report: short text for the orchestrator: verdict, confirmed findings (file:line + proposed fix), refuted ones, what the builder missed; if gates_after_last_edit is false, say so first. End the report with this list, unchanged except steps 2 and 6:
1. read git diff origin/main in the worktree yourself;
2. RESIDUAL fixes only (the automatic fix round already handled the confirmed findings - see fix / recheck in the result); re-run tests IN FAST MODE, linters and the pre-commit hook AFTER the last edit (the full suite only if the code changed since the last green full suite, once);
3. commit the exact files in the worktree, rebase on origin/main, push (exit codes read outside pipes);
4. deploy or apply migrations only per the project's own procedure;
5. close the claim;
6. report back to the PM agent IN THE BACKGROUND, AFTER the deploy verification result has been read (or after the push if nothing is deployed) - never during the deploy, it would record "pushed" instead of the state reached; do not end the session or commit the PM's files before its answer; then commit only the paths it names, after reading each hunk.`,
  { label: 'synthesis', phase: 'Synthesis', schema: {
    type: 'object',
    properties: {
      verdict: { type: 'string', enum: ['ready', 'needs_fixes', 'reject'] },
      confirmed: { type: 'array', items: { type: 'object', properties: {
        severity: { type: 'string', enum: ['blocking', 'should-fix'] },
        file: { type: 'string' }, line: { type: 'integer' },
        claim: { type: 'string' }, evidence: { type: 'string' }, fix: { type: 'string' },
      }, required: ['severity', 'file', 'claim', 'evidence', 'fix'] } },
      refuted: { type: 'array', items: { type: 'string' } },
      missed_by_builder: { type: 'array', items: { type: 'string' } },
      report: { type: 'string' },
    },
    required: ['verdict', 'confirmed', 'refuted', 'missed_by_builder', 'report'],
  } })

// One bounded fix round. It never runs twice: whatever is left goes back as needs_fixes.
const fp = fixPlan(synthesis)
let fix = null
let recheck = null
let escalated = null
let integrity = []
if (!fp.run) {
  log(`Fix: not run (${synthesis ? 'verdict ' + synthesis.verdict + ', ' + fp.findings.length + ' confirmed' : 'no synthesis'})`)
} else {
  phase('Fix')
  const WT = build.worktree
  log(`Fix: one Sonnet round on ${fp.findings.length} confirmed finding(s) in ${WT}`)
  // No isolation here: isolation 'worktree' would create a NEW worktree. The agent works
  // in the build worktree by absolute path, so the guard below is a hard one.
  fix = await agent(
    `You fix confirmed findings in the existing worktree ${WT}. Your current directory is a SHARED tree where other sessions work, so:
- EVERY Bash command starts with cd "${WT}" && ; every Edit/Write uses an absolute path starting with ${WT}/.
- BEFORE any edit run: cd "${WT}" && test "$(git rev-parse --show-toplevel)" = "${WT}"; echo rc=$?  If rc is not 0, edit NOTHING, set toplevel_ok=false and a non-empty error.
- Right after that guard, BEFORE any edit: cd "${WT}" && git write-tree > f 2>&1; echo rc=$?  and report the hash read from f as tree_before.
- Modify only these staged files: ${JSON.stringify(build.staged)}. Create no new file.
- Fix each confirmed finding below. You NEVER run the full suite of a test that embeds mutants (the re-check runs it once on your final code).
${BUDGET}
- AFTER your LAST edit, and not before: re-run EVERY test of this list IN FAST MODE (child mode, plus the mutants you add or that the finding targets, via the filter) against the candidate (exact commands): ${JSON.stringify(build.benches.map(b => b.cmd))}; run the project's linters on each touched file; stage the exact files (git add <files>, never a blanket add); run the project's pre-commit hook. Then report staged (git diff --cached --name-only, re-read after your last add) and tree_after (cd "${WT}" && git write-tree, run after that last add). Every exit code is read OUTSIDE a pipe (cmd > file 2>&1; echo "rc=$?").
- Commit nothing, push nothing, deploy nothing, touch no shared database or remote host.

CONFIRMED FINDINGS (JSON):
${JSON.stringify(fp.findings, null, 2)}

PLAN (context):
${PLAN}`,
    { label: 'fix', phase: 'Fix', model: 'sonnet', schema: {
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
  const stray = fix ? outsideStaged(fix.staged, build.staged) : []
  if (!fix) escalated = 'fix agent died'
  else if (fix.error) escalated = `fix agent error: ${fix.error}`
  else if (!fix.toplevel_ok) escalated = 'fix agent refused: git toplevel is not the build worktree'
  else if (stray.length) escalated = `fix staged file(s) outside the build: ${stray.join(', ')}`
  if (escalated) {
    log(`Fix escalated, no re-check: ${escalated}`)
  } else {
    recheck = await agent(
      `${COMMON}

Angle: RE-CHECK of the single fix round already applied in ${WT}. Fix report: ${JSON.stringify(fix)}
Findings that were confirmed: ${JSON.stringify(fp.findings)}
${BUDGET}
Step charged with the FULL SUITE: YOU, once, on the final code (the last of the whole lot). Start it detached at the beginning and do step 1 while it runs.
1. For EACH finding the fix report lists as fixed: re-apply, in a COPY in your scratch directory, the original mutation taken from its evidence. It must now make the test go RED in child mode (mutation_red = true).
2. The full suite started above, against the fixed candidate: a fix can regress another criterion. It is the ONLY full suite of this step. Everything must be green. List any regression.
3. MEASURE the worktree, do not trust the fix report (every command starts with cd, exit codes read outside a pipe):
   - staged_measured = git -C "${WT}" diff --cached --name-only (index against the worktree HEAD, which is how the build listed its staged files; if HEAD is not origin/main use git -C "${WT}" diff --cached origin/main --name-only instead, and say which one you chose);
   - tree_measured = git -C "${WT}" write-tree;
   - wt_changed = (tree_measured differs from ${JSON.stringify(fix.tree_before)}), an exact comparison with the fix agent's tree_before.`,
      { label: 'recheck', phase: 'Fix', schema: {
        type: 'object',
        properties: {
          checks: { type: 'array', items: { type: 'object', properties: { claim: { type: 'string' }, mutation_red: { type: 'boolean' }, evidence: { type: 'string' } }, required: ['claim', 'mutation_red', 'evidence'] } },
          full_suite_green: { type: 'boolean' },
          regressions: { type: 'array', items: { type: 'string' } },
          staged_measured: { type: 'array', items: { type: 'string' } },
          tree_measured: { type: 'string' },
          wt_changed: { type: 'boolean' },
        },
        required: ['checks', 'full_suite_green', 'regressions', 'staged_measured', 'tree_measured', 'wt_changed'],
      } })
    if (recheck) {
      integrity = fixIntegrity(fix, recheck, build.staged)
      for (const pb of integrity) log(`Fix integrity: ${pb}`)
    }
  }
}

// Final verdict: 'ready' only when the synthesis was ready with nothing confirmed, or the
// fix round ran, nothing escalated, nothing left unfixed, every mutation red, suite green.
let final_verdict = 'needs_fixes'
if (synthesis && synthesis.verdict === 'reject') final_verdict = 'reject'
else if (synthesis && synthesis.verdict === 'ready' && synthesis.confirmed.length === 0) final_verdict = 'ready'
else if (fp.run && !escalated && fix && recheck && fix.not_fixed.length === 0 &&
         recheck.checks.length > 0 && recheck.checks.every(c => c.mutation_red) && recheck.full_suite_green &&
         fix.gates_after_last_edit && integrity.length === 0) final_verdict = 'ready'
log(`Final verdict: ${final_verdict}${escalated ? ' (fix escalated: ' + escalated + ')' : ''}`)

return { triage, graph, build, reviews, synthesis, fix, recheck, fix_integrity: integrity, final_verdict }
