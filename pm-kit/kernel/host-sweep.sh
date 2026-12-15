#!/usr/bin/env bash
# host-sweep.sh — name (and, on request, kill) the orphaned processes that eat a small dev machine.
# Portable kernel script: carries no project nouns. The patterns come from the profile
# (PF_HOST_PROC_PATTERNS) or the environment; with none, there is nothing to match.
#
# WHY  A laptop with little RAM and disk was found with hundreds of orphaned throw-away web
#      servers, a test database left running for a day and parallel OCR jobs. Vigilance failed;
#      this is the measure (the pre-flight "host" section) and the remedy (this script).
#
# USAGE
#   host-sweep.sh                      dry run (default): list the matching processes with PID, age,
#                                      RSS, PPID and whether they are orphans (PPID 1). Kills nothing.
#   host-sweep.sh --apply              kill, BY PID (TERM, then KILL after 5 s), only the orphans (PPID 1, or
#                                      adopted by init/systemd/launchd) older than the maximum age. Never `pkill -f` (it matches its own shell).
#   host-sweep.sh --summary            one machine-readable line, read by pm-preflight.sh
#   host-sweep.sh --conf <profile>     read PF_HOST_* from this profile (default: the environment)
#   host-sweep.sh --max-age-s <n>      override the age limit, in seconds (tests)
#   host-sweep.sh --self-test          fake `sleep` processes, one orphan and one not; only the orphan dies
#
# PROFILE KEYS (all optional; an absent key turns the check off or takes the documented default)
#   PF_HOST_PROC_PATTERNS   ERE matched against the full command line. Empty = nothing to match.
#   PF_HOST_PROC_MAX_AGE_H  hours (default 2)
#   PF_HOST_PROC_SPARE_RE   ERE. A matching process that bounds ITSELF with `--timeout <s>` (the last one before ` -- `) is
#                           spared, with all its descendants, while its age <= that timeout + PF_HOST_PROC_SPARE_GRACE_S (120).
#                           Needed because a detached job launcher is adopted by init exactly like an orphan (a live 43 min
#                           test suite was killed that way). No readable `--timeout` = not spared: a spare rule never
#                           protects a process for ever.
#   PF_HOST_PROC_GUARDED_RE + PF_HOST_PROC_GUARD_RE   a process matching the first is spared while a process matching the
#                           second (its idle watcher, which stops it by itself) is alive. Watcher dead = orphan again.
#
# EXIT  0 done / clean · 1 self-test failed · 3 nothing measured (no pattern, `ps` unusable, self-test
#       could not build its fixture). macOS: not tested; `ps -o etime` is parsed, `etimes` is not used.
set -u

APPLY=0; SUMMARY=0; SELFTEST=0; CONF=""; MAX_AGE_S=""
while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1; shift ;;
    --summary) SUMMARY=1; shift ;;
    --self-test) SELFTEST=1; shift ;;
    --conf) [ $# -ge 2 ] || { echo "host-sweep: --conf needs a value" >&2; exit 3; }; CONF="$2"; shift 2 ;;
    --max-age-s) [ $# -ge 2 ] || { echo "host-sweep: --max-age-s needs a value" >&2; exit 3; }; MAX_AGE_S="$2"; shift 2 ;;
    -h|--help) awk 'NR==1{next} /^#/{print;next} {exit}' "$0"; exit 0 ;;
    *) echo "host-sweep: unknown arg '$1'" >&2; exit 3 ;;
  esac
done

SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

if [ -n "$CONF" ]; then
  [ -f "$CONF" ] || { echo "host-sweep: NOT RUN — profile '$CONF' not found" >&2; exit 3; }
  # shellcheck disable=SC1090
  . "$CONF"
fi

# Self-test first: it sets its own patterns and runs this script as a child.
if [ "$SELFTEST" = 1 ]; then
  TAG="hsweeptest$$x$RANDOM"
  _tcleanup() {
    for _p in $(ps -axo pid=,args= 2>/dev/null | awk -v t="$TAG" -v me="$$" '$1 != me && $2 !~ /awk$/ && index($0, t) { print $1 }'); do
      case "$_p" in ''|*[!0-9]*) ;; *) kill -KILL "$_p" 2>/dev/null ;; esac
    done
  }
  trap '_tcleanup; rm -rf "${TD:-}" 2>/dev/null' EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
  TD="$(mktemp -d "${TMPDIR:-/tmp}/host-sweep-test.XXXXXX")" || { echo "host-sweep --self-test: no temp dir — NOT MEASURED" >&2; exit 3; }
  _fail=0
  _chk() { if [ "$2" = "$3" ]; then echo "  PASS $1"; else echo "  FAIL $1 (expected $2, got $3)"; _fail=$((_fail + 1)); fi; }
  _alive() { kill -0 "$1" 2>/dev/null && [ "$(ps -p "$1" -o stat= 2>/dev/null | cut -c1)" != "Z" ] && echo alive || echo dead; }
  echo "host-sweep --self-test"
  bash -c "exec -a ${TAG}-child sleep 300" & CHILD=$!
  if command -v setsid >/dev/null 2>&1; then
    ( setsid bash -c "exec -a ${TAG}-orphan sleep 300" >/dev/null 2>&1 & )
  else
    ( nohup bash -c "exec -a ${TAG}-orphan sleep 300" >/dev/null 2>&1 & )
  fi
  sleep 3
  ORPHAN=$(ps -axo pid=,args= 2>/dev/null | awk -v t="${TAG}-orphan" 'index($0, t) { print $1; exit }')
  case "$ORPHAN" in ''|*[!0-9]*) echo "  host-sweep --self-test: orphan fixture did not start — NOT MEASURED"; exit 3 ;; esac
  export PF_HOST_PROC_PATTERNS="$TAG"; unset PF_HOST_PROC_SPARE_RE PF_HOST_PROC_GUARDED_RE PF_HOST_PROC_GUARD_RE
  bash "$SELF" --max-age-s 1 > "$TD/dry.out" 2>&1; _rc=$?
  _chk "dry-run rc" 0 "$_rc"
  _chk "dry-run lists the orphan" 1 "$(grep -c "$ORPHAN.*orphan" "$TD/dry.out")"
  _chk "dry-run kills nothing" "alive alive" "$(_alive "$ORPHAN") $(_alive "$CHILD")"
  bash "$SELF" --apply --max-age-s 3600 > "$TD/young.out" 2>&1
  _chk "apply spares an orphan younger than the limit" "alive alive" "$(_alive "$ORPHAN") $(_alive "$CHILD")"
  bash "$SELF" --apply --max-age-s 1 > "$TD/apply.out" 2>&1; _rc=$?
  _chk "apply rc" 0 "$_rc"
  sleep 1
  _chk "apply kills the old orphan, spares the non-orphan" "dead alive" "$(_alive "$ORPHAN") $(_alive "$CHILD")"
  # spare rule: a detached launcher within its own --timeout lives, one past it or without a bound dies
  _orph() { ( setsid bash -c "exec -a '$1' sleep 300" >/dev/null 2>&1 & ); }
  _pid() { ps -axo pid=,args= 2>/dev/null | awk -v t="$1" '$2 !~ /awk$/ && index($0, t) { print $1; exit }'; }
  if command -v setsid >/dev/null 2>&1; then
    _orph "${TAG}-jobA --timeout 5 --timeout 600 -- x"; _orph "${TAG}-jobB -- x --timeout 600"; _orph "${TAG}-jobC --timeout=600"
    sleep 3; _a=$(_pid "${TAG}-jobA"); _b=$(_pid "${TAG}-jobB"); _c=$(_pid "${TAG}-jobC")
    PF_HOST_PROC_SPARE_RE="${TAG}-job" bash "$SELF" --max-age-s 1 > "$TD/sp0.out" 2>&1
    _chk "spare: dry-run names it" "spared" "$(awk -v p="$_a" '$1 == p { print $5 }' "$TD/sp0.out")"
    PF_HOST_PROC_SPARE_RE="${TAG}-job" bash "$SELF" --apply --max-age-s 1 > "$TD/sp.out" 2>&1
    _chk "spare: bounded job lives (last --timeout wins), bound only after -- dies, --timeout=N lives" "alive dead alive" "$(_alive "$_a") $(_alive "$_b") $(_alive "$_c")"
    _orph "${TAG}-jobD --timeout 1 -- x"; sleep 3; _d=$(_pid "${TAG}-jobD")
    PF_HOST_PROC_SPARE_GRACE_S=0 PF_HOST_PROC_SPARE_RE="${TAG}-job" bash "$SELF" --apply --max-age-s 1 > "$TD/sp3.out" 2>&1
    _chk "spare: past its own --timeout it dies, the others live" "dead alive" "$(_alive "$_d") $(_alive "$_a")"
    _orph "${TAG}-base"; _orph "x${TAG}-guard"; sleep 2; _a2=$(_pid "${TAG}-base"); _g=$(_pid "${TAG}-guard")
    _gs() { PF_HOST_PROC_PATTERNS="${TAG}-base" PF_HOST_PROC_GUARDED_RE="${TAG}-base" PF_HOST_PROC_GUARD_RE="${TAG}-guard" bash "$SELF" --apply --max-age-s 1 > "$TD/g.out" 2>&1; }
    _gs; _chk "guard: base spared while its watcher lives" "alive alive" "$(_alive "$_a2") $(_alive "$_g")"
    kill -KILL "$_g"; sleep 0.5; _gs; _chk "guard: watcher dead, base killed" "dead" "$(_alive "$_a2")"
    bash "$SELF" --apply --max-age-s 1 > "$TD/sp2.out" 2>&1
    _chk "spare: without the key the same job is killed" "dead dead" "$(_alive "$_a") $(_alive "$_c")"
  fi
  _chk "summary counts the survivor" "count=1" "$(bash "$SELF" --summary --max-age-s 1 | tr ' ' '\n' | grep '^count=')"
  kill "$CHILD" 2>/dev/null; wait "$CHILD" 2>/dev/null
  _tcleanup; sleep 0.5
  _left=$(ps -axo pid=,args= 2>/dev/null | awk -v t="$TAG" -v me="$$" '$1 != me && $2 !~ /awk$/ && index($0, t) { n++ } END { print n + 0 }')
  _chk "nothing left behind" 0 "$_left"
  if [ "$_fail" -eq 0 ]; then echo "host-sweep --self-test: OK"; exit 0; fi
  echo "host-sweep --self-test: $_fail FAILURE(S)"; exit 1
fi

PATTERNS="${PF_HOST_PROC_PATTERNS:-}"
if [ -z "$PATTERNS" ]; then
  echo "host-sweep: nothing to match — PF_HOST_PROC_PATTERNS is empty (set it in the profile)" >&2; exit 3
fi
if [ -z "$MAX_AGE_S" ]; then
  _h="${PF_HOST_PROC_MAX_AGE_H:-2}"
  case "$_h" in ''|*[!0-9]*) _h=2 ;; esac
  MAX_AGE_S=$((_h * 3600))
fi
case "$MAX_AGE_S" in ''|*[!0-9]*) echo "host-sweep: bad age limit '$MAX_AGE_S'" >&2; exit 3 ;; esac

GRACE="${PF_HOST_PROC_SPARE_GRACE_S:-120}"; case "$GRACE" in ''|*[!0-9]*) GRACE=120 ;; esac
TMP="$(mktemp -d "${TMPDIR:-/tmp}/host-sweep.XXXXXX")" || { echo "host-sweep: no temp dir — NOT MEASURED" >&2; exit 3; }
trap 'rm -rf "$TMP" 2>/dev/null' EXIT; trap 'exit 143' TERM; trap 'exit 130' INT

# One snapshot of the process table. etime is `[[dd-]hh:]mm:ss`, parsed here (no `etimes` on macOS).
# Orphan = parent is PID 1, or a reaper that adopts orphans in PID 1's place (init, systemd, launchd: under WSL or
# a systemd user session the adopter is not PID 1). Excluded: this script, its ancestors and its own children (the `ps` below), so a pattern can never match itself.
ps -axo pid=,ppid=,etime=,rss=,args= > "$TMP/ps.txt" 2>/dev/null
if [ ! -s "$TMP/ps.txt" ]; then echo "host-sweep: \`ps\` gave nothing usable — NOT MEASURED" >&2; exit 3; fi
HS_PAT="$PATTERNS" HS_SPARE="${PF_HOST_PROC_SPARE_RE:-}" HS_GRACE="$GRACE" HS_GUARDED="${PF_HOST_PROC_GUARDED_RE:-}" HS_GUARD="${PF_HOST_PROC_GUARD_RE:-}" awk -v me="$$" '
  function secs(e,   d, p, n, s) {
    d = 0
    if (index(e, "-")) { split(e, p, "-"); d = p[1] + 0; e = p[2] }
    n = split(e, p, ":")
    if (n == 3) s = p[1] * 3600 + p[2] * 60 + p[3]
    else if (n == 2) s = p[1] * 60 + p[2]
    else s = p[1] + 0
    return d * 86400 + s
  }
  { pid = $1; ppid[pid] = $2; et[pid] = $3; rss[pid] = $4
    a = $0; sub(/^ *[0-9]+ +[0-9]+ +[^ ]+ +[0-9]+ */, "", a); args[pid] = a; order[++n] = pid }
  END {
    for (p = me; p > 1 && !(p in skip); p = ppid[p]) skip[p] = 1
    pat = ENVIRON["HS_PAT"]; sre = ENVIRON["HS_SPARE"]
    if (sre != "") for (i = 1; i <= n; i++) { p = order[i]
      if (args[p] !~ sre) continue
      h = args[p]; if ((c = index(h, " -- ")) > 0) h = substr(h, 1, c)
      lim = ""; while (match(h, /--timeout[ =][0-9]+/)) { lim = substr(h, RSTART + 10, RLENGTH - 10); h = substr(h, RSTART + RLENGTH) }
      if (lim != "" && secs(et[p]) <= lim + ENVIRON["HS_GRACE"]) root[p] = 1 }
    gd = ENVIRON["HS_GUARDED"]; gr = ENVIRON["HS_GUARD"]; guard = 0
    if (gd != "" && gr != "") {
      for (i = 1; i <= n; i++) if (!(order[i] in skip) && args[order[i]] ~ gr) guard = 1
      if (guard) for (i = 1; i <= n; i++) if (args[order[i]] ~ gd) root[order[i]] = 1 }
    for (i = 1; i <= n; i++) { p = order[i]
      if (p in skip || ppid[p] == me) continue
      if (args[p] !~ pat) continue
      q = ppid[p]; split(args[q], w, " "); b = w[1]; sub(/.*\//, "", b)
      orph = (q == 1 || b == "init" || b == "systemd" || b == "launchd") ? 1 : 0
      for (a = p; orph && a > 1 && (a in ppid) && !((a, p) in seen); a = ppid[a]) { seen[a, p] = 1; if (a in root) orph = 2 }
      printf "%s\t%s\t%d\t%s\t%s\t%d\n", p, q, secs(et[p]), rss[p], args[p], orph } }' "$TMP/ps.txt" > "$TMP/match.tsv"

if [ "$SUMMARY" = 1 ]; then
  awk -F'\t' -v lim="$MAX_AGE_S" '
    { n++; r += $4; if ($3 > old) old = $3; if ($3 > lim) over++
      if ($6 == 1) { o++; orss += $4; if ($3 > lim) oo++ } }
    END { printf "count=%d over=%d oldest_s=%d rss_kb=%d orphans=%d orphans_over=%d orphan_rss_kb=%d\n", n, over, old, r, o, oo, orss }' "$TMP/match.tsv"
  exit 0
fi

N=$(wc -l < "$TMP/match.tsv" | tr -d ' ')
echo "host-sweep: $N process(es) match /$PATTERNS/ — age limit $( [ $((MAX_AGE_S % 3600)) -eq 0 ] && echo "$((MAX_AGE_S / 3600))h" || echo "${MAX_AGE_S}s") ($( [ "$APPLY" = 1 ] && echo APPLY || echo 'dry-run' ))"
if [ "$N" -gt 0 ]; then
  printf '  %-7s %-7s %9s %8s  %-8s %s\n' PID PPID AGE_S RSS_MB ORPHAN COMMAND
  awk -F'\t' -v lim="$MAX_AGE_S" '{ c = substr($5, 1, 90)
    printf "  %-7s %-7s %9d %8.1f  %-8s %s\n", $1, $2, $3, $4 / 1024, ($6 == 1 ? ($3 > lim ? "orphan*" : "orphan") : ($6 == 2 ? "spared" : "no")), c }' "$TMP/match.tsv"
  echo "  (orphan* = orphan older than the limit: the only ones --apply kills; spared = live job bounded by its own --timeout, or watched by its idle guard)"
fi

if [ "$APPLY" != 1 ]; then
  [ "$N" -gt 0 ] && echo "host-sweep: dry-run — nothing killed. Re-run with --apply to kill the orphan* rows."
  exit 0
fi

KILLED=0
while IFS="$(printf '\t')" read -r pid _ppid age _rss cmd orph; do
  [ "$orph" = 1 ] && [ "$age" -gt "$MAX_AGE_S" ] || continue
  now="$(ps -p "$pid" -o args= 2>/dev/null | sed 's/^ *//')"
  [ "$now" = "$cmd" ] || { echo "  skip $pid — command changed since the snapshot (PID reused?)"; continue; }
  kill -TERM "$pid" 2>/dev/null
  i=0
  while [ "$i" -lt 10 ] && kill -0 "$pid" 2>/dev/null && [ "$(ps -p "$pid" -o stat= 2>/dev/null | cut -c1)" != "Z" ]; do sleep 0.5; i=$((i + 1)); done
  if kill -0 "$pid" 2>/dev/null && [ "$(ps -p "$pid" -o stat= 2>/dev/null | cut -c1)" != "Z" ]; then
    kill -KILL "$pid" 2>/dev/null; echo "  killed $pid (KILL after 5 s)"
  else
    echo "  killed $pid (TERM)"
  fi
  KILLED=$((KILLED + 1))
done < "$TMP/match.tsv"
echo "host-sweep: $KILLED orphan(s) killed"
exit 0
