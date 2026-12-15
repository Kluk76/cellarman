#!/usr/bin/env bash
# lot-watch.sh — watch the "lots" (Claude Code Workflow runs) and report the ones that go wrong.
# Portable kernel script: carries no project nouns. The Claude paths come from $HOME and from the
# repository (the repository = the common root of the `git` that holds this script; project slug =
# that path with every non-alphanumeric character replaced by "-").
#
# WHY   A lot ran for 1 h 30 before anyone saw that its BUILD agent was replaying 9 full test
#       suites (reserved for the verifier), and another one died without any alert. This is the
#       measure. A watcher that only lives while a session relaunches it cannot see a dead lot:
#       run it from a timer too (--watch-all, see pm-kit/LESSONS.md L26).
#
# WHAT IT READS (nothing else) — ~/.claude/projects/<slug>/<session>/ :
#   subagents/workflows/<runId>/journal.jsonl      `started` / `result` per agent (active = started without result)
#   subagents/workflows/<runId>/agent-<id>.meta.json   mtime = start of the agent; worktreePath (build agent)
#   subagents/workflows/<runId>/agent-<id>.jsonl   transcript: mtime = last activity
#   workflows/<runId>.json                         present = run finished (status killed / completed ...) => ignored
#   /proc/<pid>/{cwd,cmdline,environ,stat}         processes of a run = cwd or command line under the run's
#                                                  worktree, OR environment carrying LOT_RUN_ID=<runId>,
#                                                  OR pid/pgid of a heartbeat run=<runId>
#   <PF_LOT_HB_DIR>/<pid>                          heartbeats of a test wrapper (key=value: run= pid= pgid= ...), mtime = last beat
#   ../<session>.jsonl                             the session transcript: mtime = is the session still alive?
#
# USAGE
#   lot-watch.sh [--conf <profile>] [--run <runId>] [--all-sessions]
#        report: one line per active run, then the ALERTS. Default: runs active in the last 24 h;
#        --all-sessions = no time limit.
#   lot-watch.sh --wait [--every <s>=60] [--exit-on-alert]
#        loop; prints each NEW alert (de-duplicated by type+run+agent) as it appears, KEEPS GOING, and
#        exits when the watched run(s) END (--run <id> = that one; otherwise every active run):
#        4 if at least one alert was emitted during the watch, 0 otherwise. Every alert line starts with "ALERT".
#        --exit-on-alert = the older behaviour: print the report and exit 4 at the first alert.
#        Form to launch in the background right after a Workflow "lot":  lot-watch.sh --run <runId> --wait
#   lot-watch.sh --watch-all
#        ONE pass (no loop) over every active run of the project, meant for a timer: a NEW alert =>
#        $PF_LOT_ALERT_CMD "<line>"; a run finished less than PF_LOT_DONE_WINDOW_MIN minutes ago and never swept =>
#        $PF_LOT_DONE_CMD <runId> once; writes the `last-pass` timestamp (dead-man switch). Exit 0 (3 if nothing measured).
#        Memory in PF_LOT_STATE_DIR: alerts already sent (an alert that went away and came back is sent again), runs swept.
#   lot-watch.sh --summary                  one machine-readable line (a pre-flight could read it; NOT wired)
#   lot-watch.sh --slots                    lot slots, instant measure (no CPU snapshot): "slots used=N max=M free=K runs=...".
#        Counts like TOO MANY (active, non-abandoned runs, all sessions). Exit 0 = at least one slot free · 4 = full · 3 = not measured.
#   lot-watch.sh --run <runId> --bilan      per-agent durations of the run, then $PF_LOT_BILAN_CMD <runId> (test passes...).
#        Also printed at the end of --wait, for every tracked run. Information only: it changes no exit code.
#   lot-watch.sh --self-test                fake session tree + real `sleep` processes; polarity of every signal
#
# SIGNALS (thresholds = profile keys)
#   SILENT     an active agent, transcript still for more than PF_LOT_IDLE_MIN min AND no process of the run alive
#   FULLSUITE  a process of the run executes a file whose source contains PF_LOT_FULLSUITE_MARKER, WITHOUT an
#              environment variable matching PF_LOT_CHILD_ENV_RE, during a phase of PF_LOT_NO_FULLSUITE_PHASES
#              (the test, the pid and the age are named)
#   LONG       an active agent for more than PF_LOT_PHASE_MAX_MIN min
#   STUCK      an active agent whose LAST transcript element is a wait call with no result (Bash sleep / until /
#              while...sleep / wait / tail --pid, or the Monitor tool) AND whose run processes used NO CPU
#              (utime+stime) between two snapshots PF_LOT_CPU_SAMPLE_S s apart (transcript unchanged in between);
#              OR a heartbeat run=<this run> older than PF_LOT_HB_STALE_S s (pid alive, or dead without a clean end).
#              It does not fire on a test that is computing, nor during a model call.
#   TOO MANY   more than PF_LOT_MAX_ACTIVE active (non-abandoned) runs, all sessions together
#   ABANDONED  (information, NEVER an alert, not counted as active) a run without workflows/<runId>.json whose
#              session is dead: session transcript AND agent transcripts still for more than PF_LOT_SESSION_DEAD_MIN
#              min, no attached process alive. The report states the worktree. Nothing is written into the
#              harness state. --watch-all hands it to PF_LOT_DONE_CMD once, like a finished run (automatic sweep).
#   RESUMED    (information) a run whose workflows/<runId>.json says finished but whose journal.jsonl is newer
#              than that json: the harness writes the json only at the END, so a resume (resumeFromRunId, same
#              runId) keeps the first attempt's terminal state during the whole resume. Such a run is ACTIVE
#              (alerts, --wait, TOO MANY), and can be ABANDONED like a run without json. --wait, if it sees the
#              run finished on its first measure, measures once more after --every before concluding (resume
#              launched, nothing written yet).
#   FULLSUITE does not judge a `-c` shell wrapper nor a launch wrapper (timeout/env/nice/... or a .sh script):
#   only the real test process is judged. A test ABSENT from origin/main (new, created by the lot) is not
#   judged either: its mutants are the lot's own.
#
#   A REPLACED agent no longer counts: after a cut the harness relaunches the same call (same `key` in the journal) under a
#   new agentId and never writes a `result` for the old one; without this the old one fired SILENT then LONG until the end.
#
# PROFILE KEYS (all optional; default in parentheses)
#   PF_LOT_BILAN_CMD ("")  command run with <runId> in the end-of-run summary, bounded by PF_LOT_ALERT_TIMEOUT_S; a failure is reported, no effect
#   PF_LOT_IDLE_MIN (20)  PF_LOT_PHASE_MAX_MIN (45)  PF_LOT_NO_FULLSUITE_PHASES ("Build Fix")
#   PF_LOT_EVERY_S (60: --wait step)  PF_LOT_CPU_SAMPLE_S (60: gap between the two CPU snapshots)
#   PF_LOT_HB_STALE_S (90: stale heartbeat)  PF_LOT_HB_DIR (empty = heartbeats ignored)
#   PF_LOT_SESSION_DEAD_MIN (120)  PF_LOT_MAX_ACTIVE (4)
#   PF_LOT_FULLSUITE_MARKER (MUT_FILTER)  PF_LOT_CHILD_ENV_RE (BENCH_CHILD=1|MUT_FILTER=)
#   (the ERE is tested against every NAME=value line of the process environment)
#   PF_LOT_FULLSUITE_ALLOWED_LABELS ("recheck:"; agent-label prefixes, space separated): the re-check may run the
#        full suite once; an active agent with such a label does not arm FULLSUITE for its phase (the fixer `fix:`
#        stays judged, and a fix: + a recheck: active together keep the phase guarded: the test cannot be
#        tied to one agent).
#   PF_LOT_DONE_CMD ("")  command run ONCE with <runId> when --wait sees the run end, or when --watch-all sees a
#        run finished inside the window; its output is copied into the report, bounded by PF_LOT_DONE_TIMEOUT_S (300);
#        a failure is reported and changes no exit code. The value is a command line run as `sh -c "exec <value> <runId>"`.
#   PF_LOT_ALERT_CMD ("")  same for every NEW alert, the alert line as one argument; bound PF_LOT_ALERT_TIMEOUT_S (60)
#   PF_LOT_STATE_DIR (${XDG_STATE_HOME:-$HOME/.local/state}/lot-watch)  PF_LOT_DONE_WINDOW_MIN (30)
#   PF_LOT_DEADMAN_MIN (20): the report and --summary say "automatic watch silent" when `last-pass` is older
#        (or absent while PF_LOT_ALERT_CMD is set): the timer is stopped, the first session that runs lot-watch sees it.
#
# TEST KNOBS (self-test only; do not set in production)
#   LOT_WATCH_PROJECTS_DIR  replaces ~/.claude/projects/<slug>      LOT_WATCH_REPO  replaces the repository root
#   LOT_WATCH_NO_PROFILE=1  skip profile discovery (the self-test's own runs must not read one)
#   LOT_WATCH_TEST_CMDLINE_BENCH=1  a process whose command line contains `tests/<x>.<ext>` counts as running a
#                           test WITHOUT reading its source (the file may not exist)
#
# EXIT  0 nothing to report / finished run(s) without alert · 4 alert (--wait: at least one emitted) ·
#       1 self-test failed · 3 nothing measured (folder not found, no /proc, unknown run, no python3, profile
#       not found). macOS: needs /proc, so it exits 3 "not measured" and claims nothing; NOT TESTED there.
set -u

MODE=report; CONF=""; RUN=""; ALLS=0; EVERY=""; EXITONALERT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --conf) [ $# -ge 2 ] || { echo "lot-watch: --conf needs a value" >&2; exit 3; }; CONF="$2"; shift 2 ;;
    --run) [ $# -ge 2 ] || { echo "lot-watch: --run needs a value" >&2; exit 3; }; RUN="$2"; shift 2 ;;
    --all-sessions) ALLS=1; shift ;;
    --wait) MODE="wait"; shift ;;
    --every) [ $# -ge 2 ] || { echo "lot-watch: --every needs a value" >&2; exit 3; }; EVERY="$2"; shift 2 ;;
    --exit-on-alert) EXITONALERT=1; shift ;;
    --watch-all) MODE=watchall; shift ;;
    --summary) MODE=summary; shift ;;
    --slots) MODE=slots; shift ;;
    --bilan) MODE=bilan; shift ;;
    --self-test) MODE=selftest; shift ;;
    -h|--help) awk 'NR==1{next} /^#/{print;next} {exit}' "$0"; exit 0 ;;
    *) echo "lot-watch: unknown arg '$1'" >&2; exit 3 ;;
  esac
done

# Linux only: the process table is read from /proc. Say so, claim nothing.
if [ "$(uname -s 2>/dev/null)" != Linux ] || [ ! -d /proc/self ]; then
  echo "lot-watch: not measured: needs /proc (Linux)" >&2; exit 3
fi

SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
KIT_DIR="$(cd "$(dirname "$SELF")/.." && pwd)"
# shellcheck disable=SC1091
. "$KIT_DIR/kernel/profile-lib.sh" || { echo "lot-watch: cannot load profile-lib.sh" >&2; exit 3; }

# The self-test is hermetic: no profile, no inherited PF_LOT_* setting.
if [ "$MODE" = selftest ]; then
  _pfx="PF_"   # (built in two parts: conf-surface.sh reads literal PF_ names as profile keys)
  for _v in $(compgen -v | grep "^${_pfx}LOT_"); do unset "$_v"; done
  CONF=""
else
  if [ -n "$CONF" ]; then
    pm_find_profile "$CONF" || { echo "lot-watch: NOT MEASURED — profile '$CONF' not found" >&2; exit 3; }
  elif [ -n "${LOT_WATCH_NO_PROFILE:-}" ]; then
    CONF=""                         # test knob: the self-test children never read a profile
  else
    pm_find_profile "" || CONF=""   # no profile: the documented defaults apply
  fi
  # The profile derives its hook paths from REPO_ROOT: the checkout that carries this script.
  PM_REPO_ROOT="${PM_REPO_ROOT:-$(cd "$KIT_DIR" && git rev-parse --show-toplevel 2>/dev/null)}"
  export PM_REPO_ROOT
  pm_repo_root || REPO_ROOT=""
  export REPO_ROOT KIT_DIR
  if [ -n "$CONF" ]; then
    # shellcheck disable=SC1090
    . "$CONF"
  fi
fi
EVERY="${EVERY:-${PF_LOT_EVERY_S:-60}}"
if [ "$MODE" = bilan ] && [ -z "$RUN" ]; then echo "lot-watch: --bilan needs --run <runId>" >&2; exit 3; fi
case "$EVERY" in ''|*[!0-9]*) echo "lot-watch: bad --every '$EVERY'" >&2; exit 3 ;; esac

read -r -d '' PYSRC <<'PY'
import os, re, sys, json, time, glob, subprocess

E = os.environ
now = time.time()
repo = E["LW_REPO"]
proj = E["LW_PROJ"]
idle_s = int(E["LW_IDLE_MIN"]) * 60
long_s = int(E["LW_PHASE_MAX_MIN"]) * 60
nofull = E["LW_NOFULL"].split()
marker = E["LW_MARKER"]
child_re = re.compile(E["LW_CHILD_RE"])
only_run = E.get("LW_RUN", "")
all_sessions = E.get("LW_ALLS") == "1"
cpu_sample_s = int(E.get("LW_CPU_SAMPLE_S", "60"))
hb_stale_s = int(E.get("LW_HB_STALE_S", "90"))
hb_dir = E.get("LW_HB_DIR", "")
dead_s = int(E.get("LW_SESSION_DEAD_MIN", "120")) * 60
max_active = int(E.get("LW_MAX_ACTIVE", "4"))
keys_out = sys.argv[1]
stat_out = sys.argv[2]
alerts_out = sys.argv[3]
test_cmd = E.get("LOT_WATCH_TEST_CMDLINE_BENCH") == "1"
runs_out = sys.argv[4]
fin_out = sys.argv[5]
done_window_s = int(E.get("LW_DONE_WINDOW_MIN", "30")) * 60
allowed_labels = E.get("LW_ALLOWED_LABELS", "").split()

if not os.path.isdir("/proc/self") or not os.path.isdir(proj):
    sys.stderr.write("lot-watch: NOT MEASURED - /proc or project folder not found (%s)\n" % proj)
    sys.exit(3)

def mt(p):
    try:
        return os.stat(p).st_mtime
    except OSError:
        return None

def mins(s):
    return int(s // 60)

# ---- process table (one snapshot) ----
hz = os.sysconf("SC_CLK_TCK")
btime = 0
try:
    for ln in open("/proc/stat"):
        if ln.startswith("btime"):
            btime = int(ln.split()[1])
except OSError:
    pass

def snapshot():
    t = {}
    tnow = time.time()
    for d in os.listdir("/proc"):
        if not d.isdigit():
            continue
        pid = int(d)
        try:
            raw = open("/proc/%d/stat" % pid).read()
            f = raw[raw.rindex(")") + 2:].split()
            state, ppid, start = f[0], int(f[1]), int(f[19])
            cpu = int(f[11]) + int(f[12])
            cmd = open("/proc/%d/cmdline" % pid, "rb").read().replace(b"\0", b" ").decode("utf8", "replace").strip()
        except (OSError, ValueError, IndexError):
            continue
        try:
            cwd = os.readlink("/proc/%d/cwd" % pid)
        except OSError:
            cwd = ""
        lotrun = ""
        try:
            for l in open("/proc/%d/environ" % pid, "rb").read().split(b"\0"):
                if l.startswith(b"LOT_RUN_ID="):
                    lotrun = l[11:].decode("utf8", "replace")
                    break
        except OSError:
            pass
        t[pid] = {"pid": pid, "ppid": ppid, "state": state, "cmd": cmd, "cwd": cwd, "cpu": cpu, "lotrun": lotrun,
                  "age": tnow - (btime + start / float(hz))}
    return t

procs = snapshot()
skip = set()
p = os.getpid()
while p in procs and p > 1 and p not in skip:
    skip.add(p)
    p = procs[p]["ppid"]

SHELLS = ("bash", "zsh", "sh", "dash", "fish")
WRAPPERS = {"timeout", "env", "nice", "nohup", "setsid", "stdbuf", "ionice", "flock", "time", "chrt", "taskset"}
def is_shell_c(pr):
    parts = pr["cmd"].split()
    return bool(parts) and os.path.basename(parts[0]) in SHELLS and " -c" in pr["cmd"]

def live(pr):
    if pr["pid"] in skip or pr["state"] == "Z" or not pr["cmd"]:
        return False
    first = os.path.basename(pr["cmd"].split()[0])
    if first in SHELLS and " -c" not in pr["cmd"]:
        return False  # an idle interactive shell: does not prove the agent is alive
    return True

def under(pr, wts):
    for w in wts:
        if pr["cwd"] == w or pr["cwd"].startswith(w + "/"):
            return True
        if re.search(re.escape(w) + r"(?![\w.-])", pr["cmd"]):
            return True
    return False

def attached(pr, r):
    return under(pr, r["wts"]) or (pr["lotrun"] != "" and pr["lotrun"] == r["id"]) or pr["pid"] in r["hbpids"]

def run_procs(table, r):
    # The DESCENDANTS of an attached process count too (a database server or an interpreter that changed its cwd and
    # environment). The seed includes the idle shell scripts that live() rejects, so that their children are seen.
    seed = set(pid for pid, pr in table.items() if pr["state"] != "Z" and attached(pr, r))
    kids = {}
    for pid, pr in table.items():
        kids.setdefault(pr["ppid"], []).append(pid)
    todo = list(seed)
    while todo:
        for c in kids.get(todo.pop(), []):
            if c not in seed:
                seed.add(c)
                todo.append(c)
    return [table[pid] for pid in seed if live(table[pid])]

def new_bench_in_wt(path, wts):
    """True if the test is ABSENT from origin/main (new, created by the lot): checked in the worktree that holds it."""
    for w in wts:
        if path.startswith(w + "/"):
            rel = path[len(w) + 1:]
            try:
                if subprocess.run(["git", "-C", w, "rev-parse", "--verify", "-q", "origin/main"], timeout=10,
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0:
                    return False
                return subprocess.run(["git", "-C", w, "cat-file", "-e", "origin/main:" + rel], timeout=10,
                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0
            except (OSError, subprocess.SubprocessError):
                return False
    return False

def bench_of(pr):
    """Path of the test file this process runs (source containing the marker), or None.
    A wrapping `-c` shell (the agent's Bash) carries the path on its command line but not the environment of the
    real test: it is not judged, its child is."""
    if is_shell_c(pr):
        return None
    # Launch wrapper (timeout, env, nice... or a .sh script): it carries the test path as an argument, not the test's
    # environment (`timeout 540 env X_BENCH_CHILD=1 php test.php`: the variable lives only in the env of the php).
    # The real test process, its descendant, is judged in its place (measured: a false FULLSUITE alert on a wrapped test).
    _a0 = (pr["cmd"].split() or [""])[0]
    if os.path.basename(_a0) in WRAPPERS or _a0.endswith(".sh"):
        return None
    if test_cmd:
        m = re.search(r"\S*tests/\S+\.\w+", pr["cmd"])
        if m:
            return m.group(0)
    for t in pr["cmd"].split()[1:]:
        if not (re.search(r"\.(php|py|sh|js|ts|mjs)$", t) or "/tests/" in t):
            continue
        path = t if t.startswith("/") else os.path.join(pr["cwd"], t)
        try:
            if os.path.isfile(path) and os.path.getsize(path) < 3 * 1024 * 1024:
                if marker in open(path, "rb").read().decode("utf8", "replace"):
                    return path
        except OSError:
            continue
    return None

def has_child_env(pid):
    try:
        env = open("/proc/%d/environ" % pid, "rb").read().split(b"\0")
    except OSError:
        return None  # unreadable: no conclusion
    return any(child_re.search(l.decode("utf8", "replace")) for l in env if l)

WAIT_RE = re.compile(r"(?<![\w-])(sleep|until|wait)(?![\w-])|tail\s[^|;&]*--pid")
def last_is_wait(path):
    """Is the last element of the transcript a wait call with NO result yet?"""
    try:
        sz = os.path.getsize(path)
        with open(path, "rb") as fh:
            fh.seek(max(0, sz - 262144))
            data = fh.read()
    except OSError:
        return False
    for ln in reversed(data.decode("utf8", "replace").split("\n")):
        ln = ln.strip()
        if not ln:
            continue
        try:
            j = json.loads(ln)
        except ValueError:
            continue
        if not isinstance(j, dict) or j.get("type") not in ("assistant", "user"):
            continue  # api-request-blob, attachment...: they repeat older tool_use blocks, they are not the last call
        msg = j.get("message")
        if not isinstance(msg, dict):
            continue
        c = msg.get("content")
        if not isinstance(c, list):
            return False
        if not c:
            continue
        last = c[-1]
        if not isinstance(last, dict) or last.get("type") != "tool_use":
            return False
        nm = last.get("name")
        if nm == "Monitor":
            return True
        if nm == "Bash":
            return bool(WAIT_RE.search(str((last.get("input") or {}).get("command", ""))))
        return False
    return False

def read_hbs():
    out = []
    if not hb_dir or not os.path.isdir(hb_dir):
        return out
    for f in glob.glob(os.path.join(hb_dir, "*")):
        if f.endswith(".tmp"):
            continue
        kv = {}
        try:
            for l in open(f, encoding="utf8", errors="replace"):
                if "=" in l:
                    k, v = l.rstrip("\n").split("=", 1)
                    kv[k] = v
        except OSError:
            continue
        m = mt(f)
        if m is not None and kv.get("run"):
            kv["_mtime"] = m
            out.append(kv)
    return out

def toint(x):
    try:
        return int(x)
    except (TypeError, ValueError):
        return -1

def wt_state(wts):
    ex = [w for w in wts if os.path.isdir(w)]
    if not ex:
        return "worktree absent"
    for w in ex:
        try:
            if subprocess.run(["git", "-C", w, "diff", "--cached", "--quiet"], timeout=10,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 1:
                return "worktree present with staged, uncommitted work (%s)" % w
        except (OSError, subprocess.SubprocessError):
            pass
    return "worktree present, nothing staged"

# ---- runs ----
hbs = read_hbs()
runs = []
window = None if all_sessions else 24 * 3600
for sdir in sorted(glob.glob(os.path.join(proj, "*"))):
    wfroot = os.path.join(sdir, "subagents", "workflows")
    if not os.path.isdir(wfroot):
        continue
    sess = os.path.basename(sdir)
    for rdir in sorted(glob.glob(os.path.join(wfroot, "*"))):
        rid = os.path.basename(rdir)
        sel = (not only_run) or rid == only_run
        files = glob.glob(os.path.join(rdir, "*"))
        last = max([mt(x) or 0 for x in files] or [0])
        if window is not None and not (only_run and sel) and now - last > window:
            continue
        rj = os.path.join(sdir, "workflows", rid + ".json")
        status = None
        finished = False
        if os.path.isfile(rj):
            try:
                status = json.load(open(rj)).get("status")
            except (OSError, ValueError):
                status = None
            finished = status not in ("running", "in_progress")
        # resume (same runId): the first attempt's json stays until the resume ends; a JOURNAL newer than it says the
        # run is alive (2 s tolerance: the harness writes the json right after the journal's last line). The journal
        # only: an agent transcript is sometimes flushed 3-4 s AFTER the json (measured: 3 finished runs out of 482).
        resumed = False
        if finished and (mt(os.path.join(rdir, "journal.jsonl")) or 0) > (mt(rj) or 0) + 2:
            finished = False
            resumed = True
        agents = {}
        bykey = {}
        try:
            for ln in open(os.path.join(rdir, "journal.jsonl")):
                try:
                    j = json.loads(ln)
                except ValueError:
                    continue
                aid = j.get("agentId")
                if not aid:
                    continue
                a = agents.setdefault(aid, {"id": aid, "label": "?", "phase": "?", "done": False})
                if j.get("type") == "started":
                    a["label"] = j.get("label", "?")
                    a["phase"] = j.get("phase", "?")
                    if j.get("key"):
                        bykey.setdefault(j["key"], []).append(aid)
                elif j.get("type") == "result":
                    a["done"] = True
        except OSError:
            pass
        wts = []
        for aid, a in agents.items():
            a["haswt"] = False
            mp = os.path.join(rdir, "agent-%s.meta.json" % aid)
            a["t0"] = mt(mp) or now
            a["tpath"] = os.path.join(rdir, "agent-%s.jsonl" % aid)
            a["tact"] = mt(a["tpath"]) or a["t0"]
            try:
                wp = json.load(open(mp)).get("worktreePath")
                if wp:
                    a["haswt"] = True
                    if wp.rstrip("/") not in wts:
                        wts.append(wp.rstrip("/"))
            except (OSError, ValueError):
                pass
        # same call relaunched (same key): the previous agent, silent since BEFORE the next one started, is replaced
        for ids in bykey.values():
            for old, new in zip(ids, ids[1:]):
                if old != new and not agents[old]["done"] and agents[old]["tact"] <= agents[new]["t0"]:
                    agents[old]["done"] = True
                    agents[old]["replaced"] = True
        if not wts:
            wts = [w.rstrip("/") for w in glob.glob(os.path.join(repo, ".claude", "worktrees", rid + "-*"))]
        rh = [h for h in hbs if h.get("run") == rid]
        hbpids = set()
        for h in rh:
            hbpids.add(toint(h.get("pid")))
            hbpids.add(toint(h.get("pgid")))
        hbpids.discard(-1)
        runs.append({"id": rid, "sess": sess, "sdir": sdir, "rdir": rdir, "rj": rj, "finished": finished,
                     "status": status, "agents": agents, "wts": wts, "sel": sel, "hbs": rh, "hbpids": hbpids,
                     "abandoned": False, "resumed": resumed})

if only_run and not any(r["sel"] for r in runs):
    sys.stderr.write("lot-watch: NOT MEASURED - run '%s' not found under %s\n" % (only_run, proj))
    sys.exit(3)

# ---- attachment, abandonment ----
for r in runs:
    r["rp"] = [] if r["finished"] else run_procs(procs, r)
    if r["finished"] or (os.path.isfile(r["rj"]) and not r["resumed"]):
        continue
    sm = mt(os.path.join(r["sdir"] + ".jsonl"))
    if sm is None or now - sm <= dead_s:
        continue  # session transcript not found (no conclusion) or recent: the session lives
    if any(now - a["tact"] <= dead_s for a in r["agents"].values()):
        continue
    if r["rp"]:
        continue
    r["abandoned"] = True

active_all = [r for r in runs if not r["finished"] and not r["abandoned"]]
active_sel = [r for r in active_all if r["sel"]]
abandoned = [r for r in runs if r["abandoned"] and r["sel"]]

# ---- --slots: slots, no CPU snapshot ----
if E.get("LW_SLOTS") == "1":
    print("slots used=%d max=%d free=%d runs=%s" % (
        len(active_all), max_active, max(0, max_active - len(active_all)), ",".join(r["id"] for r in active_all) or "-"))
    sys.exit(0 if len(active_all) < max_active else 4)

# ---- --bilan: per-agent durations ----
if E.get("LW_BILAN") == "1":
    for r in [x for x in runs if x["sel"]]:
        ag = sorted(r["agents"].values(), key=lambda a: a["t0"])
        if not ag:
            print("lot-watch: SUMMARY run %s: no agent in the journal, duration not measured" % r["id"])
            continue
        print("lot-watch: SUMMARY run %s: %d min from the first agent to the last activity, %d agent(s)"
              % (r["id"], mins(max(a["tact"] for a in ag) - ag[0]["t0"]), len(ag)))
        for a in ag:
            print("    %4d min  %s%s" % (mins(max(0, a["tact"] - a["t0"])), a["label"],
                                          "  (replaced after a cut)" if a.get("replaced") else ("" if a["done"] else "  (no result)")))
    sys.exit(0)

# ---- STUCK: candidates, then two CPU snapshots ----
def has_result(r, aid):
    try:
        for ln in open(os.path.join(r["rdir"], "journal.jsonl")):
            if '"result"' in ln and aid in ln:
                j = json.loads(ln)
                if j.get("type") == "result" and j.get("agentId") == aid:
                    return True
    except (OSError, ValueError):
        pass
    return False

cands = []
for r in active_sel:
    for a in r["agents"].values():
        # an agent without worktreePath (e.g. a verifier) is attached to no process of the run: its CPU measures 0, it is not judged
        if not a["done"] and a["haswt"] and last_is_wait(a["tpath"]):
            cands.append((r, a))
blocked = {}
if cands:
    cpu1 = {}
    for r, a in cands:
        for pr in r["rp"]:
            cpu1[pr["pid"]] = pr["cpu"]
    tr1 = dict((a["id"], mt(a["tpath"])) for r, a in cands)
    time.sleep(max(0, cpu_sample_s))
    procs2 = snapshot()
    for r, a in cands:
        rp2 = run_procs(procs2, r)
        delta = sum(max(0, pr["cpu"] - cpu1.get(pr["pid"], 0)) for pr in rp2)
        # re-read AFTER the 2nd snapshot: an agent that returned its result during the sample is not stuck
        if delta == 0 and mt(a["tpath"]) == tr1[a["id"]] and not has_result(r, a["id"]):
            blocked[(r["id"], a["id"])] = True

# ---- report ----
lines = []
alerts = []   # (key, text)
cnt = {"silent": 0, "fullsuite": 0, "long": 0, "stuck": 0, "toomany": 0}
def alert(kind, key, txt):
    cnt[kind] += 1
    alerts.append((key, txt))

for r in active_sel:
    act = [a for a in r["agents"].values() if not a["done"]]
    rp = r["rp"]
    phases = sorted(set(a["phase"] for a in act))
    if act:
        old = max(act, key=lambda a: now - a["t0"])
        head = "run %s  session %s  phase %s  agent %s  age %d min  idle %d min  processes %d" % (
            r["id"], r["sess"][:8], "/".join(phases), "+".join(a["label"] for a in act),
            mins(now - old["t0"]), mins(min(now - a["tact"] for a in act)), len(rp))
    else:
        head = "run %s  session %s  between two phases (no active agent)  processes %d" % (r["id"], r["sess"][:8], len(rp))
    lines.append(head)
    for pr in rp[:5]:
        lines.append("    pid %d  for %d min  %s" % (pr["pid"], mins(pr["age"]), pr["cmd"][:110]))
    for a in act:
        quiet = now - a["tact"]
        if quiet > idle_s and not rp:
            alert("silent", "SILENT:%s:%s" % (r["id"], a["id"]),
                  "ALERT SILENT  run %s agent %s (phase %s): transcript still for %d min (threshold %d), no process of the run alive - probably dead."
                  % (r["id"], a["label"], a["phase"], mins(quiet), idle_s // 60))
        if now - a["t0"] > long_s:
            alert("long", "LONG:%s:%s" % (r["id"], a["id"]),
                  "ALERT LONG  run %s agent %s: active for %d min in phase %s (threshold %d)."
                  % (r["id"], a["label"], mins(now - a["t0"]), a["phase"], long_s // 60))
        if blocked.get((r["id"], a["id"])):
            alert("stuck", "STUCK:%s:%s" % (r["id"], a["id"]),
                  "ALERT STUCK  run %s agent %s (phase %s): last call = a wait with no result, no CPU used by the run's processes over %d s - probably stuck."
                  % (r["id"], a["label"], a["phase"], cpu_sample_s))
    for h in r["hbs"]:
        hage = now - h["_mtime"]
        if hage > hb_stale_s:
            alert("stuck", "STUCK:%s:hb%s" % (r["id"], h.get("pid", "?")),
                  "ALERT STUCK  run %s: test-wrapper heartbeat stale for %d s (threshold %d) for pid %s (%s)."
                  % (r["id"], int(hage), hb_stale_s, h.get("pid", "?"), (h.get("cmd") or "")[:80]))
    # A fix phase holds the fixer AND the re-check; the re-check (label recheck:) may run the full suite once. Only
    # the active agents NOT exempted name the guarded phases: the fixer (fix:) stays judged, and a fix: + a recheck:
    # active together keep the phase guarded (the test cannot be tied to one agent).
    judged = [a for a in act if not any(a["label"].startswith(pf) for pf in allowed_labels)]
    guarded = [ph for ph in sorted(set(a["phase"] for a in judged)) if ph in nofull]
    if guarded:
        for pr in rp:
            b = bench_of(pr)
            if not b:
                continue
            if has_child_env(pr["pid"]) is not False:
                continue  # child variable present, or environment unreadable: no alert
            if new_bench_in_wt(b, r["wts"]):
                continue  # new test (absent from origin/main): its mutants are the lot's own
            alert("fullsuite", "FULLSUITE:%s:%d" % (r["id"], pr["pid"]),
                  "ALERT FULLSUITE OUT OF BUDGET  run %s phase %s: test %s is running (pid %d, for %d min) without a child variable - the full suite is reserved to the verifier."
                  % (r["id"], "/".join(guarded), b, pr["pid"], mins(pr["age"])))

if len(active_all) > max_active:
    alert("toomany", "TOOMANY:global:-",
          "ALERT TOOMANY  %d active lots (ceiling %d): %s."
          % (len(active_all), max_active, " ".join(r["id"] for r in active_all)))

if not active_sel:
    print("lot-watch: no active run%s." % (" (run %s finished)" % only_run if only_run else ""))
else:
    print("lot-watch: %d active run(s)" % len(active_sel))
    for l in lines:
        print(l)
for r in active_sel:
    if r["resumed"]:
        print("lot-watch: RESUMED (information) run %s: the first attempt's end file is older than the run's journal => watched as active." % r["id"])
for r in abandoned:
    print("lot-watch: ABANDONED (information, no alert) run %s session %s: no end file, session still for more than %d min, no attached process; %s."
          % (r["id"], r["sess"][:8], dead_s // 60, wt_state(r["wts"])))
if alerts:
    print("")
    for _, a in alerts:
        print(a)
else:
    if active_sel:
        print("lot-watch: no alert.")
open(runs_out, "w").write("".join(r["id"] + "\n" for r in active_sel))
fin_lines = []
for r in runs:
    if r["sel"] and r["finished"]:
        m = mt(r["rj"])
        if m is not None and now - m <= done_window_s:
            fin_lines.append("%s\t%d\n" % (r["id"], mins(now - m)))
# An ABANDONED run (dead session, no process) is swept like a finished one, once (done-swept memory); no window: it is old by definition.
for r in abandoned:
    fin_lines.append("%s\t%d\n" % (r["id"], -1))
open(fin_out, "w").write("".join(fin_lines))
open(keys_out, "w").write("\n".join(k for k, _ in alerts) + ("\n" if alerts else ""))
open(alerts_out, "w").write("".join("%s\t%s\n" % (k, t) for k, t in alerts))
open(stat_out, "w").write("runs=%d alerts=%d silent=%d fullsuite=%d long=%d stuck=%d toomany=%d abandoned=%d\n" % (
    len(active_sel), len(alerts), cnt["silent"], cnt["fullsuite"], cnt["long"], cnt["stuck"], cnt["toomany"], len(abandoned)))
PY

# ---- configuration (profile or defaults) ----
export LW_IDLE_MIN="${PF_LOT_IDLE_MIN:-20}"
export LW_PHASE_MAX_MIN="${PF_LOT_PHASE_MAX_MIN:-45}"
export LW_NOFULL="${PF_LOT_NO_FULLSUITE_PHASES-Build Fix}"
export LW_MARKER="${PF_LOT_FULLSUITE_MARKER:-MUT_FILTER}"
export LW_CHILD_RE="${PF_LOT_CHILD_ENV_RE:-BENCH_CHILD=1|MUT_FILTER=}"
export LW_CPU_SAMPLE_S="${PF_LOT_CPU_SAMPLE_S:-60}" LW_HB_STALE_S="${PF_LOT_HB_STALE_S:-90}"
export LW_SESSION_DEAD_MIN="${PF_LOT_SESSION_DEAD_MIN:-120}" LW_MAX_ACTIVE="${PF_LOT_MAX_ACTIVE:-4}"
export LW_DONE_WINDOW_MIN="${PF_LOT_DONE_WINDOW_MIN:-30}" LW_ALLOWED_LABELS="${PF_LOT_FULLSUITE_ALLOWED_LABELS-recheck:}"
DEADMAN_MIN="${PF_LOT_DEADMAN_MIN:-20}"
DONE_TIMEOUT_S="${PF_LOT_DONE_TIMEOUT_S:-300}"; ALERT_TIMEOUT_S="${PF_LOT_ALERT_TIMEOUT_S:-60}"
STATE="${PF_LOT_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/lot-watch}"
export LW_HB_DIR="${PF_LOT_HB_DIR:-}"
for _v in "$LW_IDLE_MIN" "$LW_PHASE_MAX_MIN" "$LW_CPU_SAMPLE_S" "$LW_HB_STALE_S" "$LW_SESSION_DEAD_MIN" "$LW_MAX_ACTIVE" "$LW_DONE_WINDOW_MIN" "$DEADMAN_MIN" "$DONE_TIMEOUT_S" "$ALERT_TIMEOUT_S"; do
  case "$_v" in ''|*[!0-9]*) echo "lot-watch: non-numeric threshold '$_v'" >&2; exit 3 ;; esac
done

# The main checkout, also when this script runs from a linked worktree (Claude names its project folder after it).
_repo_root() {
  local gc
  gc="$(cd "$(dirname "$SELF")" && cd "$(git rev-parse --git-common-dir 2>/dev/null)" 2>/dev/null && pwd)" || return 1
  case "$gc" in */.git) dirname "$gc" ;; *) return 1 ;; esac
}
export LW_REPO="${LOT_WATCH_REPO:-$(_repo_root || true)}"
if [ -n "${LOT_WATCH_PROJECTS_DIR:-}" ]; then
  export LW_PROJ="$LOT_WATCH_PROJECTS_DIR"
else
  _slug="$(printf '%s' "$LW_REPO" | sed 's/[^A-Za-z0-9]/-/g')"
  export LW_PROJ="$HOME/.claude/projects/$_slug"
fi
export LW_RUN="$RUN" LW_ALLS="$ALLS"

command -v python3 >/dev/null 2>&1 || { echo "lot-watch: NOT MEASURED — python3 missing" >&2; exit 3; }
[ -n "$LW_REPO" ] || { echo "lot-watch: NOT MEASURED — repository root not found" >&2; exit 3; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/lot-watch.XXXXXX")" || { echo "lot-watch: no temp dir" >&2; exit 3; }
trap 'rm -rf "$TMP" 2>/dev/null' EXIT; trap 'exit 143' TERM; trap 'exit 130' INT

# _measure: python -> $TMP/report, $TMP/keys, $TMP/stat ...; the python rc is propagated (0 | 3)
_measure() {
  PYTHONIOENCODING=utf-8 python3 -c "$PYSRC" "$TMP/keys" "$TMP/stat" "$TMP/alerts" "$TMP/runs" "$TMP/fin" > "$TMP/report" 2> "$TMP/err"; _mrc=$?
  return "$_mrc"
}

# _run_hook <label> <bound s> <command line> <argument>: runs `sh -c "exec <cmd> <arg>"` off stdin, output copied
# into the report (indented), bounded. Sets HOOK_RC. Never exits, never changes the script's exit code.
_run_hook() {
  local label="$1" to="$2" cmd="$3" arg="$4" hp i
  HOOK_RC=0
  : > "$TMP/hook.out"
  if command -v timeout >/dev/null 2>&1; then
    timeout -k 2 "$to" sh -c "exec $cmd \"\$1\"" lot-hook "$arg" > "$TMP/hook.out" 2>&1 < /dev/null; HOOK_RC=$?
  else
    sh -c "exec $cmd \"\$1\"" lot-hook "$arg" > "$TMP/hook.out" 2>&1 < /dev/null & hp=$!
    i=0; while kill -0 "$hp" 2>/dev/null && [ "$i" -lt "$to" ]; do sleep 1; i=$((i + 1)); done
    if kill -0 "$hp" 2>/dev/null; then kill -TERM "$hp" 2>/dev/null; sleep 1; kill -KILL "$hp" 2>/dev/null; wait "$hp" 2>/dev/null; HOOK_RC=124
    else wait "$hp"; HOOK_RC=$?; fi
  fi
  if [ "$HOOK_RC" -eq 0 ]; then echo "lot-watch: hook $label ($arg): rc 0"
  elif [ "$HOOK_RC" -eq 124 ] || [ "$HOOK_RC" -eq 137 ]; then echo "lot-watch: hook $label ($arg): FAILED, bound of ${to} s exceeded (rc $HOOK_RC) - no effect on the exit code"
  else echo "lot-watch: hook $label ($arg): FAILED rc $HOOK_RC - no effect on the exit code"; fi
  [ -s "$TMP/hook.out" ] && sed 's/^/    | /' "$TMP/hook.out" | head -40
  return 0
}
# _alert_hook <line>: hands a NEW alert to the hook. Returns 0 if sent or no hook, 1 if the hook failed.
_alert_hook() {
  [ -n "${PF_LOT_ALERT_CMD:-}" ] || return 0
  _run_hook alert "$ALERT_TIMEOUT_S" "$PF_LOT_ALERT_CMD" "$1"
  [ "$HOOK_RC" -eq 0 ]
}
# _done_hook <runId>: once per run (memory PF_LOT_STATE_DIR/done-swept), never blocking beyond the bound.
_done_hook() {
  [ -n "${PF_LOT_DONE_CMD:-}" ] || return 0
  mkdir -p "$STATE" 2>/dev/null || true
  if [ -f "$STATE/done-swept" ] && grep -qxF -- "$1" "$STATE/done-swept"; then return 0; fi
  echo "lot-watch: run $1 finished - end-of-run hook"
  _run_hook "done" "$DONE_TIMEOUT_S" "$PF_LOT_DONE_CMD" "$1"
  printf '%s\n' "$1" >> "$STATE/done-swept" 2>/dev/null || echo "lot-watch: sweep memory unwritable ($STATE) - the hook may replay"
}
# _bilan <runId>: per-agent durations, then the project hook. Information only.
_bilan() {
  LW_RUN="$1" LW_BILAN=1 PYTHONIOENCODING=utf-8 python3 -c "$PYSRC" /dev/null /dev/null /dev/null /dev/null /dev/null 2>/dev/null \
    || echo "lot-watch: SUMMARY run $1: not measured"
  [ -n "${PF_LOT_BILAN_CMD:-}" ] && _run_hook bilan "$ALERT_TIMEOUT_S" "$PF_LOT_BILAN_CMD" "$1"
  return 0
}
# _deadman: says whether the timer (--watch-all) is silent. Quiet with no alert hook AND no pass ever written.
_deadman() {
  local lp="$STATE/last-pass" ts age
  if [ ! -f "$lp" ]; then
    [ -n "${PF_LOT_ALERT_CMD:-}" ] && echo "lot-watch: automatic watch silent: no --watch-all pass recorded ($STATE)"
    return 0
  fi
  ts=""; read -r ts < "$lp" || true
  case "$ts" in ''|*[!0-9]*) echo "lot-watch: automatic watch silent: last-pass unreadable ($lp)"; return 0 ;; esac
  age=$(( ($(date +%s) - ts) / 60 ))
  [ "$age" -gt "$DEADMAN_MIN" ] && echo "lot-watch: automatic watch silent for $age min (threshold $DEADMAN_MIN) - is the --watch-all timer stopped?"
  return 0
}

if [ "$MODE" != selftest ]; then
  case "$MODE" in
    watchall)
      mkdir -p "$STATE" 2>/dev/null || { echo "lot-watch: NOT MEASURED - state folder unusable ($STATE)" >&2; exit 3; }
      _measure; rc=$?
      if [ "$rc" -ne 0 ]; then cat "$TMP/err" >&2; exit 3; fi
      cat "$TMP/report"
      _tab="$(printf '\t')"; _sent="$STATE/alerts-sent"; : >> "$_sent"
      # an alert that went away leaves the memory: if it comes back, it is sent again
      grep -xFf "$TMP/keys" "$_sent" > "$TMP/sent.new" 2>/dev/null || : > "$TMP/sent.new"
      while IFS="$_tab" read -r _k _txt; do
        [ -n "$_k" ] || continue
        grep -qxF -- "$_k" "$TMP/sent.new" && continue
        echo "lot-watch: new alert $_k"
        if _alert_hook "$_txt"; then printf '%s\n' "$_k" >> "$TMP/sent.new"; fi
      done < "$TMP/alerts"
      cp "$TMP/sent.new" "$_sent" 2>/dev/null || echo "lot-watch: alert memory not written ($_sent)"
      while IFS="$_tab" read -r _id _agemin; do
        [ -n "$_id" ] || continue
        _done_hook "$_id"
      done < "$TMP/fin"
      date +%s > "$STATE/last-pass"
      exit 0 ;;
    report)
      _measure; rc=$?
      cat "$TMP/report"; cat "$TMP/err" >&2
      [ "$rc" -eq 0 ] || exit 3
      _deadman
      [ -s "$TMP/keys" ] && exit 4
      exit 0 ;;
    slots)
      LW_RUN="" LW_SLOTS=1 PYTHONIOENCODING=utf-8 python3 -c "$PYSRC" /dev/null /dev/null /dev/null /dev/null /dev/null 2> "$TMP/err"; rc=$?
      case "$rc" in 0|4) exit "$rc" ;; *) cat "$TMP/err" >&2; echo "slots not measured (rc $rc)" >&2; exit 3 ;; esac ;;
    bilan) _bilan "$RUN"; exit 0 ;;
    summary)
      _measure; rc=$?
      if [ "$rc" -ne 0 ]; then cat "$TMP/err" >&2; echo "lot-watch: NOT MEASURED"; exit 3; fi
      printf 'lot-watch: %s\n' "$(cat "$TMP/stat")"; _deadman; exit 0 ;;
    wait)
      : > "$TMP/seen"; : > "$TMP/tracked"; ALERTED=0; _tab="$(printf '\t')"; FIRSTPASS=1
      [ -n "$RUN" ] && printf '%s\n' "$RUN" >> "$TMP/tracked"
      _deadman
      # same memory as --watch-all (alert key, not text): an alert the timer already sent does not go out twice
      mkdir -p "$STATE" 2>/dev/null || true; _sent="$STATE/alerts-sent"; : >> "$_sent" 2>/dev/null || true
      while :; do
        _measure; rc=$?
        if [ "$rc" -ne 0 ]; then cat "$TMP/err" >&2; exit 3; fi
        cat "$TMP/runs" >> "$TMP/tracked"
        if [ "$EXITONALERT" = 1 ] && [ -s "$TMP/keys" ]; then cat "$TMP/report"; exit 4; fi
        while IFS="$_tab" read -r _k _txt; do
          [ -n "$_k" ] || continue
          grep -qxF -- "$_k" "$TMP/seen" && continue
          printf '%s\n' "$_k" >> "$TMP/seen"; printf '%s\n' "$_txt"; ALERTED=1
          grep -qxF -- "$_k" "$_sent" 2>/dev/null && continue
          if _alert_hook "$_txt"; then printf '%s\n' "$_k" >> "$_sent" 2>/dev/null || true; fi
        done < "$TMP/alerts"
        # run already finished on the first measure: maybe a resume that has written nothing yet => measure once more
        if [ "$FIRSTPASS" = 1 ] && grep -q '^runs=0 ' "$TMP/stat"; then
          FIRSTPASS=0; sleep "$EVERY"; continue
        fi
        FIRSTPASS=0
        if grep -q '^runs=0 ' "$TMP/stat"; then
          sort -u "$TMP/tracked" > "$TMP/tracked.u"
          while IFS= read -r _id; do [ -n "$_id" ] && { _bilan "$_id"; _done_hook "$_id"; }; done < "$TMP/tracked.u"
          if [ "$ALERTED" = 1 ]; then echo "lot-watch: watched run(s) finished, alert(s) emitted during the watch."; exit 4; fi
          echo "lot-watch: watched run(s) finished, no alert."; exit 0
        fi
        sleep "$EVERY"
      done ;;
  esac
fi

# ═══════════════════════════ --self-test ═══════════════════════════
TD="$TMP/fx"; PIDS=""
_cleanup() {
  for _p in $PIDS; do pkill -KILL -P "$_p" 2>/dev/null; kill -KILL "$_p" 2>/dev/null; wait "$_p" 2>/dev/null; done
  rm -rf "$TMP" 2>/dev/null
}
trap '_cleanup' EXIT; trap 'exit 143' TERM; trap 'exit 130' INT
_fail=0
_chk() { if [ "$2" = "$3" ]; then echo "  PASS $1"; else echo "  FAIL $1 (expected $2, got $3)"; _fail=$((_fail + 1)); fi; }
_has() { grep -c "$2" "$1" 2>/dev/null | tr -d ' '; }
# _touch <file> <minutes in the past>
_touch() { python3 -c 'import os,sys,time; t=time.time()-float(sys.argv[2])*60; os.utime(sys.argv[1],(t,t))' "$1" "$2"; }
# _mkrun <id> <phase> <label> <worktree|-> <agent age min> <idle min> [finished]
S="$TD/proj/sess0001-fake"
_mkrun() {
  local id="$1" phase="$2" label="$3" wt="$4" age="$5" quiet="$6" fin="${7:-}" d="$S/subagents/workflows/$1" ag="a$1"
  mkdir -p "$d" "$S/workflows"
  printf '{"type":"launched"}\n{"type":"started","key":"k","agentId":"%s","label":"%s","phase":"%s"}\n' "$ag" "$label" "$phase" > "$d/journal.jsonl"
  if [ "$wt" = "-" ]; then printf '{"description":"%s","workflowPhase":"%s"}' "$label" "$phase" > "$d/agent-$ag.meta.json"
  else printf '{"description":"%s","workflowPhase":"%s","worktreePath":"%s"}' "$label" "$phase" "$wt" > "$d/agent-$ag.meta.json"; fi
  : > "$d/agent-$ag.jsonl"
  _touch "$d/agent-$ag.meta.json" "$age"; _touch "$d/agent-$ag.jsonl" "$quiet"
  if [ -n "$fin" ]; then printf '{"runId":"%s","status":"killed"}' "$id" > "$S/workflows/$id.json"; fi
}
# _spawn <worktree> <argv0> [VAR=1]: a real `sleep` (purged env: the test's own LW_* would match the child pattern) whose cwd is in the worktree
_spawn() {
  local wt="$1" a0="$2" ev="${3:-LW_NOOP=1}" here="$PWD"
  cd "$wt" || return 1
  env -i PATH="$PATH" "$ev" LW_ARGV0="$a0" bash -c 'a0=$LW_ARGV0; unset LW_ARGV0; exec -a "$a0" sleep 300' >/dev/null 2>&1 &
  PIDS="$PIDS $!"; LASTPID=$!
  cd "$here" || return 1
}
echo "lot-watch --self-test"
export LOT_WATCH_PROJECTS_DIR="$TD/proj" LOT_WATCH_REPO="$TD/repo" LOT_WATCH_NO_PROFILE=1
mkdir -p "$TD/repo" "$S"
unset LOT_WATCH_TEST_CMDLINE_BENCH
export PF_LOT_STATE_DIR="$TD/state0"
export PF_LOT_MAX_ACTIVE=99 PF_LOT_CPU_SAMPLE_S=1 PF_LOT_HB_STALE_S=90 PF_LOT_HB_DIR="$TD/hb" PF_LOT_SESSION_DEAD_MIN=120
mkdir -p "$TD/hb" "$TD/scratch"
mk_wt() { mkdir -p "$TD/wt/$1/tests"; printf '<?php // test\n$f = getenv("X_MUT_FILTER");\n' > "$TD/wt/$1/tests/x.php"; }
for w in A B C D G; do mk_wt "wf_$w-1"; done
# A: Build, full test without child variable, agent for 50 min, fresh transcript  => FULLSUITE + LONG, not SILENT
_mkrun wf_A Build build:lot "$TD/wt/wf_A-1" 50 1
_spawn "$TD/wt/wf_A-1" "php $TD/wt/wf_A-1/tests/x.php"; PA=$LASTPID
# B: Build, SAME test but with the child variable, transcript silent 30 min but process alive => nothing
_mkrun wf_B Build build:lot "$TD/wt/wf_B-1" 10 30
_spawn "$TD/wt/wf_B-1" "php $TD/wt/wf_B-1/tests/x.php" "X_BENCH_CHILD=1"
# C: Verify, full test without variable => nothing (phase allowed)
_mkrun wf_C Verify verify:mutation "$TD/wt/wf_C-1" 10 1
_spawn "$TD/wt/wf_C-1" "php $TD/wt/wf_C-1/tests/x.php"
# D: Fix, no process, silent 30 min, age 31 => SILENT only
_mkrun wf_D Fix fix:lot "$TD/wt/wf_D-1" 31 30
# E: finished run (json killed), old active agent => ignored
_mkrun wf_E Build build:lot "$TD/wt/wf_E-1" 120 120 fin
# F: recent active agent, no process, idle 5 min => nothing (under the thresholds)
_mkrun wf_F Build build:lot - 5 5
# G: test file not found, command line only: nothing without the test knob, FULLSUITE with it
_mkrun wf_G Build build:lot "$TD/wt/wf_G-1" 10 1
_spawn "$TD/wt/wf_G-1" "php /nonexistent/tests/y.php"
sleep 1
_rep() { bash "$SELF" --run "$1" > "$TD/rep.$1" 2>&1; echo $?; }
_chk "A rc 4" 4 "$(_rep wf_A)"
_chk "A: FULLSUITE names the test and the pid" 1 "$(grep -c "FULLSUITE OUT OF BUDGET.*wf_A-1/tests/x.php.*pid $PA" "$TD/rep.wf_A")"
_chk "A: LONG on" 1 "$(_has "$TD/rep.wf_A" 'ALERT LONG')"
_chk "A: SILENT off (process alive, fresh transcript)" 0 "$(_has "$TD/rep.wf_A" 'ALERT SILENT')"
_chk "B rc 0 (child variable => no FULLSUITE; process alive => not SILENT; young => not LONG)" 0 "$(_rep wf_B)"
_chk "B: no alert" 0 "$(_has "$TD/rep.wf_B" 'ALERT')"
_chk "C rc 0 (Verify phase: full suite allowed)" 0 "$(_rep wf_C)"
_chk "D rc 4" 4 "$(_rep wf_D)"
_chk "D: SILENT on" 1 "$(_has "$TD/rep.wf_D" 'ALERT SILENT')"
_chk "D: LONG off (31 < 45)" 0 "$(_has "$TD/rep.wf_D" 'ALERT LONG')"
_chk "E rc 0 (finished run ignored)" 0 "$(_rep wf_E)"
_chk "E: says \"no active run\"" 1 "$(_has "$TD/rep.wf_E" 'no active run')"
_chk "F rc 0 (under the thresholds)" 0 "$(_rep wf_F)"
_chk "G rc 0 without the test knob (source not found)" 0 "$(_rep wf_G)"
export LOT_WATCH_TEST_CMDLINE_BENCH=1
_chk "G rc 4 with the test knob (command line)" 4 "$(_rep wf_G)"
_chk "G: FULLSUITE on" 1 "$(_has "$TD/rep.wf_G" 'ALERT FULLSUITE')"
unset LOT_WATCH_TEST_CMDLINE_BENCH
# phase off the list: the same A turns green for FULLSUITE if "Build" is no longer guarded
_chk "A: FULLSUITE off when Build is no longer guarded" "0" "$(PF_LOT_NO_FULLSUITE_PHASES="Fix" bash "$SELF" --run wf_A 2>&1 | grep -c 'ALERT FULLSUITE')"
_chk "unknown run rc 3" 3 "$(bash "$SELF" --run wf_nope > "$TD/x" 2>&1; echo $?)"
# --wait
bash "$SELF" --run wf_D --wait --every 1 --exit-on-alert > "$TD/w1" 2>&1; _rc=$?
_chk "--wait --exit-on-alert on a run in alert: rc 4" 4 "$_rc"
_chk "--wait prints the report" 1 "$(_has "$TD/w1" 'ALERT SILENT')"
bash "$SELF" --run wf_E --wait --every 1 > "$TD/w2" 2>&1; _rc=$?
_chk "--wait on a finished run: rc 0" 0 "$_rc"
# _tr <runId> wait|waitres|text|monitor|other: last element of the transcript of agent a<runId>
_tr() {
  local f="$S/subagents/workflows/$1/agent-a$1.jsonl" cmd="sleep 300"
  case "$2" in
    wait) printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"%s"}}]}}\n' "$cmd" > "$f" ;;
    monitor) printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Monitor","input":{}}]}}\n' > "$f" ;;
    waitres) printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"%s"}}]}}\n{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}\n' "$cmd" > "$f" ;;
    text) printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"%s"}}]}}\n{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"thinking"}]}}\n' "$cmd" > "$f" ;;
    other) printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls -la"}}]}}\n' > "$f" ;;
  esac
  _touch "$f" "${3:-1}"
}
# _busy <cwd> [VAR=val]: a real process that burns CPU, given cwd, purged env. The loop is BOUNDED (a few minutes at
# most): a self-test killed before its cleanup must not leave an endless loop behind.
_busy() {
  local wt="$1" ev="${2:-LW_NOOP=1}" here="$PWD"
  cd "$wt" || return 1
  env -i PATH="$PATH" "$ev" sh -c 'i=0; while [ $i -lt 30000000 ]; do i=$((i+1)); done' >/dev/null 2>&1 &
  PIDS="$PIDS $!"; LASTPID=$!
  cd "$here" || return 1
}
_killpid() { kill -KILL "$1" 2>/dev/null; wait "$1" 2>/dev/null; }
_rc() { bash "$SELF" "$@" > "$TD/o.last" 2>&1; echo $?; }

# STUCK
for w in K1 K2 K3 K4 K5 K6 K7 K8; do mk_wt "wf_$w-1"; done
_mkrun wf_K1 Build build:lot "$TD/wt/wf_K1-1" 10 1; _tr wf_K1 wait 1; _spawn "$TD/wt/wf_K1-1" sleep
_chk "STUCK fires: wait with no result + zero CPU" 1 "$(_rep wf_K1 >/dev/null; _has "$TD/rep.wf_K1" 'ALERT STUCK')"
_mkrun wf_K2 Build build:lot "$TD/wt/wf_K2-1" 10 1; _tr wf_K2 wait 1; _busy "$TD/wt/wf_K2-1"; PB2=$LASTPID
_chk "STUCK does not fire: a process of the run uses CPU" 0 "$(_rep wf_K2 >/dev/null; _has "$TD/rep.wf_K2" 'ALERT STUCK')"
_killpid "$PB2"
_mkrun wf_K3 Build build:lot "$TD/wt/wf_K3-1" 10 1; _tr wf_K3 waitres 1; _spawn "$TD/wt/wf_K3-1" sleep
_chk "STUCK does not fire: the wait got its result" 0 "$(_rep wf_K3 >/dev/null; _has "$TD/rep.wf_K3" 'ALERT STUCK')"
_tr wf_K3 text 1
_chk "STUCK does not fire: last element = model text" 0 "$(_rep wf_K3 >/dev/null; _has "$TD/rep.wf_K3" 'ALERT STUCK')"
_tr wf_K3 other 1
_chk "STUCK does not fire: last call is not a wait" 0 "$(_rep wf_K3 >/dev/null; _has "$TD/rep.wf_K3" 'ALERT STUCK')"
_tr wf_K3 monitor 1
_chk "STUCK fires: Monitor tool, zero CPU" 1 "$(_rep wf_K3 >/dev/null; _has "$TD/rep.wf_K3" 'ALERT STUCK')"
# stale / fresh heartbeat
_mkrun wf_K4 Build build:lot - 10 1
printf 'run=wf_K4\npid=999999\npgid=999999\nstarted=1\ncmd=php test\ncwd=/x\nout=/x\n' > "$TD/hb/999999"; _touch "$TD/hb/999999" 5
_chk "STUCK fires: stale heartbeat (dead pid, no clean end)" 1 "$(_rep wf_K4 >/dev/null; _has "$TD/rep.wf_K4" 'ALERT STUCK')"
_mkrun wf_K5 Build build:lot - 10 1
printf 'run=wf_K5\npid=999998\npgid=999998\n' > "$TD/hb/999998"
_chk "STUCK does not fire: fresh heartbeat" 0 "$(_rep wf_K5 >/dev/null; _has "$TD/rep.wf_K5" 'ALERT STUCK')"
rm -f "$TD/hb/999999" "$TD/hb/999998"
# attachment by LOT_RUN_ID, cwd outside the worktree
_mkrun wf_K6 Build build:lot - 10 30
_spawn "$TD/scratch" sleep "LOT_RUN_ID=wf_K6"
_chk "process outside the worktree + LOT_RUN_ID: prevents SILENT" 0 "$(_rep wf_K6 >/dev/null; _has "$TD/rep.wf_K6" 'ALERT SILENT')"
_mkrun wf_K7 Build build:lot - 10 30
_chk "control: same run without a process => SILENT" 1 "$(_rep wf_K7 >/dev/null; _has "$TD/rep.wf_K7" 'ALERT SILENT')"
_mkrun wf_K8 Build build:lot "$TD/wt/wf_K8-1" 10 1; _tr wf_K8 wait 1
_busy "$TD/scratch" "LOT_RUN_ID=wf_K8"; PB8=$LASTPID
_chk "the CPU of a process attached by LOT_RUN_ID counts (no STUCK)" 0 "$(_rep wf_K8 >/dev/null; _has "$TD/rep.wf_K8" 'ALERT STUCK')"
_killpid "$PB8"
# descendants: the parent (cwd in the worktree) uses no CPU, its child (cwd /, no marker) computes. Direct launch (no
# list subshell: $! must be the real parent), bounded loop, and the cleanup kills the children too.
for w in Q1 Q2; do mk_wt "wf_$w-1"; done
_mkrun wf_Q1 Build build:lot "$TD/wt/wf_Q1-1" 10 1; _tr wf_Q1 wait 1
cd "$TD/wt/wf_Q1-1" || exit 1
env -i PATH="$PATH" LW_NOOP=1 sh -c '(cd /; i=0; while [ $i -lt 30000000 ]; do i=$((i+1)); done) & wait' >/dev/null 2>&1 &
PQ1=$!; PIDS="$PIDS $PQ1"
cd "$OLDPWD" || exit 1
sleep 0.5
_chk "STUCK does not fire: a descendant (other cwd, no marker) of a process of the run uses CPU" 0 "$(_rep wf_Q1 >/dev/null; _has "$TD/rep.wf_Q1" 'ALERT STUCK')"
pkill -KILL -P "$PQ1" 2>/dev/null; _killpid "$PQ1"
# control: the same computation OUTSIDE the run, with no parentage to a process of the run => STUCK fires
_mkrun wf_Q2 Build build:lot "$TD/wt/wf_Q2-1" 10 1; _tr wf_Q2 wait 1; _spawn "$TD/wt/wf_Q2-1" sleep
_busy "$TD/scratch"; PQ2=$LASTPID
_chk "STUCK fires: CPU outside the run with no parentage to a process of the run" 1 "$(_rep wf_Q2 >/dev/null; _has "$TD/rep.wf_Q2" 'ALERT STUCK')"
_killpid "$PQ2"
# an agent without worktreePath (verifier type): never judged STUCK, even with a wait without result and CPU outside the run
for w in V1 V2 V3 V4 V5; do mk_wt "wf_$w-1"; done
_mkrun wf_V1 Verify verify:mutation - 10 1; _tr wf_V1 wait 1
_busy "$TD/scratch"; PBV=$LASTPID
_chk "STUCK does not fire: agent without worktreePath + CPU loop outside the run" 0 "$(_rep wf_V1 >/dev/null; _has "$TD/rep.wf_V1" 'ALERT STUCK')"
_killpid "$PBV"
# real format: tool_use, tool_result, api-request-blob (repeats the tool_use), api-request, attachment
_mkrun wf_V2 Build build:lot "$TD/wt/wf_V2-1" 10 1; _spawn "$TD/wt/wf_V2-1" sleep
printf '%s\n' '{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"sleep 30; cat /x/rc"}}]}}' \
  '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"0"}]}}' \
  '{"type":"api-request-blob","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"sleep 30; cat /x/rc"}}]}}' \
  '{"type":"api-request","model":"m"}' '{"type":"attachment","attachment":{}}' > "$S/subagents/workflows/wf_V2/agent-awf_V2.jsonl"
_touch "$S/subagents/workflows/wf_V2/agent-awf_V2.jsonl" 1
_chk "STUCK does not fire: real format (tool_result then repeated api-request-blob)" 0 "$(_rep wf_V2 >/dev/null; _has "$TD/rep.wf_V2" 'ALERT STUCK')"
# control: same transcript without result or blob => fires
_tr wf_V2 wait 1
_chk "STUCK fires: control, a wait tool_use with no result" 1 "$(_rep wf_V2 >/dev/null; _has "$TD/rep.wf_V2" 'ALERT STUCK')"
# attachment by the pid of a heartbeat: process with no worktree and no LOT_RUN_ID
_mkrun wf_V3 Build build:lot - 10 30
_spawn "$TD/scratch" sleep; PH=$LASTPID
printf 'run=wf_V3\npid=%s\npgid=%s\n' "$PH" "$PH" > "$TD/hb/$PH"
_chk "process attached by a heartbeat pid: prevents SILENT" 0 "$(_rep wf_V3 >/dev/null; _has "$TD/rep.wf_V3" 'ALERT SILENT')"
rm -f "$TD/hb/$PH"
# (a) a process that appears between the two snapshots and burns CPU: no STUCK (control: without it, fires)
_mkrun wf_V4 Build build:lot "$TD/wt/wf_V4-1" 10 1; _tr wf_V4 wait 1
_chk "control: no process, wait => STUCK" 1 "$(_rep wf_V4 >/dev/null; _has "$TD/rep.wf_V4" 'ALERT STUCK')"
PF_LOT_CPU_SAMPLE_S=4 bash "$SELF" --run wf_V4 > "$TD/rep.V4n" 2>&1 & _wp=$!; PIDS="$PIDS $_wp"
sleep 1.5; _busy "$TD/wt/wf_V4-1"; PBN=$LASTPID
wait "$_wp"; _killpid "$PBN"
_chk "STUCK does not fire: process appeared between the snapshots and burns CPU" 0 "$(_has "$TD/rep.V4n" 'ALERT STUCK')"
# (b) transcript touched between the snapshots, zero CPU: no STUCK
_mkrun wf_V5 Build build:lot "$TD/wt/wf_V5-1" 10 1; _tr wf_V5 wait 1; _spawn "$TD/wt/wf_V5-1" sleep
PF_LOT_CPU_SAMPLE_S=4 bash "$SELF" --run wf_V5 > "$TD/rep.V5n" 2>&1 & _wp=$!; PIDS="$PIDS $_wp"
sleep 1.5; _touch "$S/subagents/workflows/wf_V5/agent-awf_V5.jsonl" 0
wait "$_wp"
_chk "STUCK does not fire: transcript touched between the snapshots" 0 "$(_has "$TD/rep.V5n" 'ALERT STUCK')"

# --wait keeps going, de-duplicates, exits at the end of the run
_mkrun wf_W1 Build build:lot - 10 30
bash "$SELF" --run wf_W1 --wait --every 1 > "$TD/w3" 2>&1 & _wp=$!; PIDS="$PIDS $_wp"
sleep 4
_chk "--wait: the process still runs after the 1st alert" 1 "$(kill -0 "$_wp" 2>/dev/null && echo 1 || echo 0)"
_chk "--wait: the same alert is printed once" 1 "$(_has "$TD/w3" '^ALERT SILENT')"
printf '{"runId":"wf_W1","status":"completed"}' > "$S/workflows/wf_W1.json"
_i=0; while kill -0 "$_wp" 2>/dev/null && [ "$_i" -lt 15 ]; do sleep 1; _i=$((_i + 1)); done
wait "$_wp"; _rc=$?
_chk "--wait: rc 4 at the end of the run (alert emitted)" 4 "$_rc"
_mkrun wf_W2 Build build:lot - 5 5
bash "$SELF" --run wf_W2 --wait --every 1 > "$TD/w4" 2>&1 & _wp=$!; PIDS="$PIDS $_wp"
sleep 3
_chk "--wait without alert: runs while the run lives" 1 "$(kill -0 "$_wp" 2>/dev/null && echo 1 || echo 0)"
printf '{"runId":"wf_W2","status":"completed"}' > "$S/workflows/wf_W2.json"
_i=0; while kill -0 "$_wp" 2>/dev/null && [ "$_i" -lt 15 ]; do sleep 1; _i=$((_i + 1)); done
wait "$_wp"; _rc=$?
_chk "--wait: rc 0 at the end of the run (no alert)" 0 "$_rc"

# RESUMED run (same runId): the first attempt's end json stays until the resume ends
_mkrun wf_RP1 Build build:lot - 5 5 fini; _touch "$S/workflows/wf_RP1.json" 10
_chk "resume: json older than the journal => active run" 1 "$(bash "$SELF" --run wf_RP1 > "$TD/rp1" 2>&1; _has "$TD/rp1" '1 active run(s)')"
_chk "resume: RESUMED line" 1 "$(_has "$TD/rp1" 'RESUMED.*wf_RP1')"
_chk "resume still for 30 min: SILENT fires (the run is no longer ignored)" 4 "$(_mkrun wf_RP2 Fix fix:lot - 31 30 fini; _touch "$S/workflows/wf_RP2.json" 60; bash "$SELF" --run wf_RP2 > "$TD/rp2" 2>&1; echo $?)"
_mkrun wf_RP5 Build build:lot - 3 3 fini; _touch "$S/subagents/workflows/wf_RP5/journal.jsonl" 2; _touch "$S/workflows/wf_RP5.json" 2; _touch "$S/subagents/workflows/wf_RP5/agent-awf_RP5.jsonl" 0
_chk "agent transcript written after the json, journal not: finished run (not RESUMED)" 1 "$(bash "$SELF" --run wf_RP5 > "$TD/rp5" 2>&1; _has "$TD/rp5" 'no active run')"
_mkrun wf_RP3 Build build:lot - 5 5 fini; _touch "$S/workflows/wf_RP3.json" 10
bash "$SELF" --run wf_RP3 --wait --every 1 > "$TD/rp3" 2>&1 & _wp=$!; PIDS="$PIDS $_wp"
sleep 3
_chk "--wait on a resume: runs while the resume lives" 1 "$(kill -0 "$_wp" 2>/dev/null && echo 1 || echo 0)"
printf '{"runId":"wf_RP3","status":"completed"}' > "$S/workflows/wf_RP3.json"
_i=0; while kill -0 "$_wp" 2>/dev/null && [ "$_i" -lt 15 ]; do sleep 1; _i=$((_i + 1)); done
wait "$_wp"; _rc=$?
_chk "--wait on a resume: rc 0 once the resume's json is written" 0 "$_rc"
# race: --wait launched right after the resume, before its first write (measured: exit 3 s after the relaunch)
# first measure ~1.5 s (1 s CPU sample) then 3 s wait; the resume writes at 2.5 s, AFTER the first measure; check at 3.5 s
_mkrun wf_RP4 Build build:lot - 3 3 fini; _touch "$S/subagents/workflows/wf_RP4/journal.jsonl" 3; _touch "$S/workflows/wf_RP4.json" 1
bash "$SELF" --run wf_RP4 --wait --every 3 > "$TD/rp4" 2>&1 & _wp=$!; PIDS="$PIDS $_wp"
sleep 2.5; _touch "$S/subagents/workflows/wf_RP4/journal.jsonl" 0
sleep 1
_chk "--wait launched before the resume's first write: does not conclude on the first measure" 1 "$(kill -0 "$_wp" 2>/dev/null && echo 1 || echo 0)"
printf '{"runId":"wf_RP4","status":"completed"}' > "$S/workflows/wf_RP4.json"
_i=0; while kill -0 "$_wp" 2>/dev/null && [ "$_i" -lt 15 ]; do sleep 1; _i=$((_i + 1)); done
wait "$_wp"; _rc=$?
_chk "--wait race: rc 0 at the end of the resume" 0 "$_rc"

# false FULLSUITE alerts
mk_wt wf_N1-1; mk_wt wf_N2-1
_git() { git -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null "$@"; }
( cd "$TD/wt/wf_N1-1" && git init -q . && : > seed && git add seed && _git commit -q -m s && git update-ref refs/remotes/origin/main HEAD )
( cd "$TD/wt/wf_N2-1" && git init -q . && git add tests/x.php && _git commit -q -m s && git update-ref refs/remotes/origin/main HEAD )
_mkrun wf_N1 Build build:lot "$TD/wt/wf_N1-1" 10 1
_spawn "$TD/wt/wf_N1-1" "php $TD/wt/wf_N1-1/tests/x.php"
_chk "NEW test (absent from origin/main): no FULLSUITE" 0 "$(_rep wf_N1 >/dev/null; _has "$TD/rep.wf_N1" 'ALERT FULLSUITE')"
_mkrun wf_N2 Build build:lot "$TD/wt/wf_N2-1" 10 1
_spawn "$TD/wt/wf_N2-1" "php $TD/wt/wf_N2-1/tests/x.php"
_chk "real full suite (test present in origin/main): FULLSUITE fires" 1 "$(_rep wf_N2 >/dev/null; _has "$TD/rep.wf_N2" 'ALERT FULLSUITE')"
mk_wt wf_N3-1
_mkrun wf_N3 Build build:lot "$TD/wt/wf_N3-1" 10 1
_spawn "$TD/wt/wf_N3-1" "sh -c X_MUT_FILTER=1 php $TD/wt/wf_N3-1/tests/x.php"
_chk "wrapping shell -c (filter set in the command): no FULLSUITE" 0 "$(_rep wf_N3 >/dev/null; _has "$TD/rep.wf_N3" 'ALERT FULLSUITE')"
mk_wt wf_N5-1
( cd "$TD/wt/wf_N5-1" && git init -q . && git add tests/x.php && _git commit -q -m s && git update-ref refs/remotes/origin/main HEAD )
_mkrun wf_N5 Build build:lot "$TD/wt/wf_N5-1" 10 1
_spawn "$TD/wt/wf_N5-1" "timeout -k 10 540 env X_BENCH_CHILD=1 $TD/scratch/runner.sh $TD/wt/wf_N5-1/tests/x.php"
_chk "timeout/env wrapper (child variable in the command, not in its env): no FULLSUITE" 0 "$(_rep wf_N5 >/dev/null; _has "$TD/rep.wf_N5" 'ALERT FULLSUITE')"
_mkrun wf_N6 Build build:lot "$TD/wt/wf_N5-1" 10 1
_spawn "$TD/wt/wf_N5-1" "php $TD/wt/wf_N5-1/tests/x.php"
_chk "bare test beside a wrapper: the php itself fires FULLSUITE" 1 "$(_rep wf_N6 >/dev/null; _has "$TD/rep.wf_N6" 'ALERT FULLSUITE')"
mk_wt wf_N4-1
_mkrun wf_N4 Build build:lot "$TD/wt/wf_N4-1" 10 1
_spawn "$TD/wt/wf_N4-1" "php $TD/wt/wf_N4-1/tests/x.php" "X_MUT_FILTER=/^M1/"
_chk "MUT_FILTER filter in the ENV of the test: no FULLSUITE" 0 "$(_rep wf_N4 >/dev/null; _has "$TD/rep.wf_N4" 'ALERT FULLSUITE')"

# TOOMANY (separate fake project)
S5="$TD/p5/sess5-fake"; S_SAVE="$S"; S="$S5"
for i in 1 2 3 4; do _mkrun "wf_T$i" Build build:lot - 5 5; done
_chk "TOOMANY does not fire at PF_LOT_MAX_ACTIVE (4 runs, ceiling 4)" 0 "$(LOT_WATCH_PROJECTS_DIR="$TD/p5" PF_LOT_MAX_ACTIVE=4 bash "$SELF" > "$TD/t4" 2>&1; _has "$TD/t4" 'ALERT TOOMANY')"
_mkrun wf_T5 Build build:lot - 5 5
_chk "TOOMANY fires beyond it (5 runs, ceiling 4)" 1 "$(LOT_WATCH_PROJECTS_DIR="$TD/p5" PF_LOT_MAX_ACTIVE=4 bash "$SELF" > "$TD/t5" 2>&1; _has "$TD/t5" 'ALERT TOOMANY')"
S="$S_SAVE"

# ABANDONED runs (separate fake project)
P6="$TD/p6"; S6="$P6/sess6-fake"; S="$S6"
_mkrun wf_AB Build build:lot - 300 300
: > "$P6/sess6-fake.jsonl"; _touch "$P6/sess6-fake.jsonl" 300
_mkrun wf_AD Build build:lot - 5 5
_chk "abandoned: rc 0, no alert (SILENT/LONG/STUCK muted)" 0 "$(LOT_WATCH_PROJECTS_DIR="$P6" PF_LOT_MAX_ACTIVE=1 _rc --run wf_AB)"
_chk "abandoned: information line ABANDONED + worktree state" 1 "$(grep -c 'ABANDONED.*wf_AB.*worktree absent' "$TD/o.last")"
_chk "abandoned: no ALERT" 0 "$(_has "$TD/o.last" 'ALERT')"
mkdir -p "$TD/hk6"; printf '#!/bin/sh\necho "$1" >> "%s/hk6/done.log"\n' "$TD" > "$TD/hk6/done.sh"; chmod +x "$TD/hk6/done.sh"; : > "$TD/hk6/done.log"
LOT_WATCH_PROJECTS_DIR="$P6" PF_LOT_STATE_DIR="$TD/st6" PF_LOT_DONE_CMD="$TD/hk6/done.sh" bash "$SELF" --watch-all > "$TD/t6w" 2>&1
LOT_WATCH_PROJECTS_DIR="$P6" PF_LOT_STATE_DIR="$TD/st6" PF_LOT_DONE_CMD="$TD/hk6/done.sh" bash "$SELF" --watch-all > "$TD/t6w2" 2>&1
_chk "abandoned: --watch-all sweeps it, once over two passes" 1 "$(grep -c '^wf_AB$' "$TD/hk6/done.log" || :)"
_chk "abandoned: an active run is never swept" 0 "$(grep -c '^wf_AD$' "$TD/hk6/done.log" || :)"
_chk "abandoned: not counted as active (TOOMANY silent with 1 active, ceiling 1)" 0 "$(LOT_WATCH_PROJECTS_DIR="$P6" PF_LOT_MAX_ACTIVE=1 bash "$SELF" > "$TD/t6" 2>&1; _has "$TD/t6" 'ALERT TOOMANY')"
_mkrun wf_AC Build build:lot - 300 300
_spawn "$TD/scratch" sleep "LOT_RUN_ID=wf_AC"
_chk "same run with an attached live process: NOT abandoned" 0 "$(LOT_WATCH_PROJECTS_DIR="$P6" bash "$SELF" --run wf_AC > "$TD/t7" 2>&1; _has "$TD/t7" 'ABANDONED')"
S="$S_SAVE"

# ---- allowed labels, hooks, --watch-all, dead-man switch ----
# a full test under a lone recheck: agent active in Fix does not fire; under fix: it does (polarity)
for w in R1 R2 R3; do mk_wt "wf_$w-1"; done
_mkrun wf_R1 Fix recheck:lot "$TD/wt/wf_R1-1" 10 1; _spawn "$TD/wt/wf_R1-1" "php $TD/wt/wf_R1-1/tests/x.php"
_chk "lone recheck: active in Fix: no FULLSUITE" 0 "$(_rep wf_R1 >/dev/null; _has "$TD/rep.wf_R1" 'ALERT FULLSUITE')"
_mkrun wf_R2 Fix fix:lot "$TD/wt/wf_R2-1" 10 1; _spawn "$TD/wt/wf_R2-1" "php $TD/wt/wf_R2-1/tests/x.php"
_chk "control fix: in Fix: FULLSUITE fires" 1 "$(_rep wf_R2 >/dev/null; _has "$TD/rep.wf_R2" 'ALERT FULLSUITE')"
_mkrun wf_R3 Fix fix:lot "$TD/wt/wf_R3-1" 10 1; _spawn "$TD/wt/wf_R3-1" "php $TD/wt/wf_R3-1/tests/x.php"
printf '{"type":"started","key":"k2","agentId":"b2","label":"recheck:lot","phase":"Fix"}\n' >> "$S/subagents/workflows/wf_R3/journal.jsonl"
_chk "fix: AND recheck: active together: FULLSUITE fires (the fixer stays judged)" 1 "$(_rep wf_R3 >/dev/null; _has "$TD/rep.wf_R3" 'ALERT FULLSUITE')"
_chk "empty exempt label (PF_LOT_FULLSUITE_ALLOWED_LABELS=): recheck: is judged" 1 "$(PF_LOT_FULLSUITE_ALLOWED_LABELS='' bash "$SELF" --run wf_R1 2>&1 | grep -c 'ALERT FULLSUITE')"

# hooks (fake hooks that write a file)
HK="$TD/hooks"; mkdir -p "$HK"
printf '#!/bin/sh\necho "$1" >> "%s/done.log"\necho "hook output"\n' "$HK" > "$HK/done.sh"
printf '#!/bin/sh\necho "$1" >> "%s/alert.log"\n' "$HK" > "$HK/alert.sh"
printf '#!/bin/sh\necho "$1" >> "%s/fail.log"\nexit 7\n' "$HK" > "$HK/fail.sh"
printf '#!/bin/sh\nsleep 25\n' > "$HK/slow.sh"
chmod +x "$HK"/*.sh
P7="$TD/p7"; S7="$P7/sess7-fake"; S="$S7"
_mkrun wf_H1 Build build:lot - 10 30      # SILENT, no process
_mkrun wf_H2 Build build:lot - 5 5 fin    # finished just now
_mkrun wf_H3 Build build:lot - 5 5 fin; _touch "$S7/workflows/wf_H3.json" 120   # finished 2 h ago: outside the window
_hw() { LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st7" PF_LOT_DONE_CMD="$HK/done.sh" PF_LOT_ALERT_CMD="$HK/alert.sh" bash "$SELF" "$@" > "$TD/hw.out" 2>&1; echo $?; }
_chk "--watch-all: rc 0 even with an alert" 0 "$(_hw --watch-all)"
_chk "--watch-all writes last-pass (epoch)" 1 "$(grep -c '^[0-9][0-9]*$' "$TD/st7/last-pass")"
_chk "alert hook called with the alert line" 1 "$(grep -c '^ALERT SILENT.*wf_H1' "$HK/alert.log")"
_chk "run finished inside the window: end hook called with the runId" 1 "$(grep -c '^wf_H2$' "$HK/done.log")"
_chk "run finished outside the window: no hook" 0 "$(grep -c 'wf_H3' "$HK/done.log")"
_chk "hook output copied into the report" 1 "$(_has "$TD/hw.out" '| hook output')"
_chk "2nd pass rc 0" 0 "$(_hw --watch-all)"
_chk "alert already sent: not sent again" 1 "$(wc -l < "$HK/alert.log" | tr -d ' ')"
_chk "run already swept: end hook once over two passes" 1 "$(grep -c '^wf_H2$' "$HK/done.log")"
# the alert goes away, then comes back: sent again
printf '{"runId":"wf_H1","status":"completed"}' > "$S7/workflows/wf_H1.json"; _hw --watch-all >/dev/null
rm -f "$S7/workflows/wf_H1.json"; _hw --watch-all >/dev/null
_chk "alert gone then back: sent again" 2 "$(grep -c '^ALERT SILENT.*wf_H1' "$HK/alert.log")"
# dead-man switch
_chk "dead-man: fresh last-pass => nothing" 0 "$(LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st7" bash "$SELF" --summary 2>&1 | grep -c 'automatic watch silent')"
echo $(( $(date +%s) - 1800 )) > "$TD/st7/last-pass"
_chk "dead-man: last-pass 30 min old => --summary says it" 1 "$(LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st7" bash "$SELF" --summary 2>&1 | grep -c 'automatic watch silent for 3[0-9] min')"
_chk "dead-man: the report says it too" 1 "$(LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st7" bash "$SELF" 2>&1 | grep -c 'automatic watch silent for')"
_chk "dead-man: threshold PF_LOT_DEADMAN_MIN=60 => nothing" 0 "$(LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st7" PF_LOT_DEADMAN_MIN=60 bash "$SELF" --summary 2>&1 | grep -c 'automatic watch silent')"
_chk "dead-man: last-pass absent + alert hook set => says it" 1 "$(LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st7none" PF_LOT_ALERT_CMD="$HK/alert.sh" bash "$SELF" --summary 2>&1 | grep -c 'automatic watch silent')"
_chk "last-pass absent without hook: quiet" 0 "$(LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st7none" bash "$SELF" --summary 2>&1 | grep -c 'automatic watch silent')"
# hooks under --wait
_mkrun wf_H4 Build build:lot - 5 5 fin
LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st8" PF_LOT_DONE_CMD="$HK/done.sh" bash "$SELF" --run wf_H4 --wait --every 1 > "$TD/hv.out" 2>&1; _rc=$?
_chk "--wait: rc 0 unchanged, end hook called" "0 1" "$_rc $(grep -c '^wf_H4$' "$HK/done.log")"
_mkrun wf_H5 Build build:lot - 10 30
( sleep 3; printf '{"runId":"wf_H5","status":"completed"}' > "$S7/workflows/wf_H5.json" ) & _wp=$!; PIDS="$PIDS $_wp"
LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st9" PF_LOT_ALERT_CMD="$HK/alert.sh" PF_LOT_DONE_CMD="$HK/fail.sh" bash "$SELF" --run wf_H5 --wait --every 1 > "$TD/hv5.out" 2>&1; _rc=$?
_chk "--wait: failing end hook: rc 4 unchanged (alert emitted)" 4 "$_rc"
_chk "--wait: alert handed to the hook" 1 "$(grep -c '^ALERT SILENT.*wf_H5' "$HK/alert.log")"
_chk "failing hook: reported, its rc named" 1 "$(_has "$TD/hv5.out" 'hook done (wf_H5): FAILED rc 7')"
# --wait and --watch-all: the same alert (same key, different duration) goes out once
_mkrun wf_H8 Build build:lot - 10 30
LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st12" PF_LOT_ALERT_CMD="$HK/alert.sh" bash "$SELF" --watch-all > "$TD/hv8a.out" 2>&1
_n1="$(grep -c '^ALERT SILENT.*wf_H8' "$HK/alert.log")"
( sleep 3; printf '{"runId":"wf_H8","status":"completed"}' > "$S7/workflows/wf_H8.json" ) & _wp=$!; PIDS="$PIDS $_wp"
LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st12" PF_LOT_ALERT_CMD="$HK/alert.sh" bash "$SELF" --run wf_H8 --wait --every 1 > "$TD/hv8b.out" 2>&1
_chk "watch-all then --wait, same key: sent once" "1 1" "$_n1 $(grep -c '^ALERT SILENT.*wf_H8' "$HK/alert.log")"
# bound
_mkrun wf_H6 Build build:lot - 5 5 fin
_t0=$(date +%s)
LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st10" PF_LOT_DONE_CMD="$HK/slow.sh" PF_LOT_DONE_TIMEOUT_S=2 bash "$SELF" --run wf_H6 --wait --every 1 > "$TD/hv6.out" 2>&1; _rc=$?
_dt=$(( $(date +%s) - _t0 ))
_chk "slow hook: 2 s bound respected, rc 0" "0 1" "$_rc $([ "$_dt" -lt 15 ] && echo 1 || echo 0)"
_chk "slow hook: the bound is stated" 1 "$(_has "$TD/hv6.out" 'bound of 2 s')"
# empty hooks: nothing
_mkrun wf_H7 Build build:lot - 5 5 fin
_chk "empty hooks: nothing run, rc 0" "0 0" "$(LOT_WATCH_PROJECTS_DIR="$P7" PF_LOT_STATE_DIR="$TD/st11" bash "$SELF" --watch-all > "$TD/hv7.out" 2>&1; echo $?) $(grep -c 'wf_H7' "$HK/done.log")"
S="$S_SAVE"

# replaced agent, slots, run summary
P9="$TD/p9"; S="$P9/sess9-fake"
_mkrun wf_K1 Verify verify:mutation - 60 50
printf '{"type":"started","key":"k","agentId":"awf_K1b","label":"verify:mutation","phase":"Verify"}\n' >> "$S/subagents/workflows/wf_K1/journal.jsonl"
printf '{"description":"x"}' > "$S/subagents/workflows/wf_K1/agent-awf_K1b.meta.json"; : > "$S/subagents/workflows/wf_K1/agent-awf_K1b.jsonl"
_touch "$S/subagents/workflows/wf_K1/agent-awf_K1b.meta.json" 10; _touch "$S/subagents/workflows/wf_K1/agent-awf_K1b.jsonl" 1
_d1() { LOT_WATCH_PROJECTS_DIR="$P9" PF_LOT_STATE_DIR="$TD/st13" bash "$SELF" "$@" > "$TD/d1.out" 2>&1; echo $?; }
_chk "replaced agent (same key): neither SILENT nor LONG" "0 0" "$(_d1 --run wf_K1) $(grep -c ALERT "$TD/d1.out")"
_mkrun wf_K2 Verify verify:mutation - 60 50
printf '{"type":"started","key":"OTHER","agentId":"awf_K2b","label":"verify:mutation","phase":"Verify"}\n' >> "$S/subagents/workflows/wf_K2/journal.jsonl"
_chk "control: different key, the silent old agent still alerts" "4 1" "$(_d1 --run wf_K2) $(grep -c 'ALERT SILENT' "$TD/d1.out")"
_mkrun wf_K3 Verify verify:mutation - 60 1
printf '{"type":"started","key":"k","agentId":"awf_K3b","label":"verify:mutation","phase":"Verify"}\n' >> "$S/subagents/workflows/wf_K3/journal.jsonl"
printf '{"description":"x"}' > "$S/subagents/workflows/wf_K3/agent-awf_K3b.meta.json"; : > "$S/subagents/workflows/wf_K3/agent-awf_K3b.jsonl"
_touch "$S/subagents/workflows/wf_K3/agent-awf_K3b.meta.json" 10
_chk "same key but the old agent still writes (two parallel agents): still judged" "4 1" "$(_d1 --run wf_K3) $(grep -c 'ALERT LONG' "$TD/d1.out")"
_mkrun wf_K4 Build build:lot - 5 5 'done'
_sl() { PF_LOT_MAX_ACTIVE="$1" _d1 --slots; }
_chk "--slots: 3 active of 4, one free, rc 0" "0 slots used=3 max=4 free=1 runs=wf_K1,wf_K2,wf_K3" "$(_sl 4) $(cat "$TD/d1.out")"
_chk "--slots: full, rc 4" "4 1" "$(_sl 3) $(grep -c 'used=3 max=3 free=0' "$TD/d1.out")"
_chk "--slots: not measured, rc 3" 3 "$(LOT_WATCH_PROJECTS_DIR="$TD/nowhere" bash "$SELF" --slots > /dev/null 2>&1; echo $?)"
_chk "--slots ignores --run (counts everything)" "0 1" "$(PF_LOT_MAX_ACTIVE=4 _d1 --run wf_K1 --slots) $(grep -c 'used=3' "$TD/d1.out")"
_chk "--bilan: duration, agents, replaced" "0 1 1 1" "$(_d1 --run wf_K1 --bilan) $(grep -c 'SUMMARY run wf_K1: 59 min.*2 agent' "$TD/d1.out") $(grep -c '  10 min  verify:mutation  (replaced' "$TD/d1.out") $(grep -c '   [89] min  verify:mutation  (no result)' "$TD/d1.out")"
_chk "--bilan without --run: rc 3" 3 "$(_d1 --bilan)"
printf '#!/bin/sh\necho "passes of $1"\nexit 9\n' > "$HK/bilan.sh"; chmod +x "$HK/bilan.sh"
LOT_WATCH_PROJECTS_DIR="$P9" PF_LOT_STATE_DIR="$TD/st14" PF_LOT_BILAN_CMD="$HK/bilan.sh" bash "$SELF" --run wf_K4 --wait --every 1 > "$TD/d1w.out" 2>&1; _rc=$?
_chk "--wait: summary and its hook printed, hook rc without effect" "0 1 1" "$_rc $(grep -c 'SUMMARY run wf_K4' "$TD/d1w.out") $(grep -c '| passes of wf_K4' "$TD/d1w.out")"
# STUCK: the agent returns its result during the CPU sample
_mkrun wf_K5 Build build:lot "$TD/wt/wf_K5-1" 5 1; _tr wf_K5 wait
( sleep 2; printf '{"type":"result","key":"k","agentId":"awf_K5","result":{}}\n' >> "$S/subagents/workflows/wf_K5/journal.jsonl" ) & _wp=$!; PIDS="$PIDS $_wp"
_chk "STUCK: result returned during the sample, no alert" "0 0" "$(PF_LOT_CPU_SAMPLE_S=5 _d1 --run wf_K5) $(grep -c 'ALERT STUCK' "$TD/d1.out")"
_mkrun wf_K6 Build build:lot "$TD/wt/wf_K6-1" 5 1; _tr wf_K6 wait
_chk "control: no result, STUCK fires" "4 1" "$(_d1 --run wf_K6) $(grep -c 'ALERT STUCK' "$TD/d1.out")"
S="$S_SAVE"

# --summary
bash "$SELF" --summary > "$TD/sum" 2>&1; _rc=$?
_chk "--summary rc 0" 0 "$_rc"
_chk "--summary one line, key=value format" 1 "$(grep -c '^lot-watch: runs=[0-9]* alerts=[0-9]* silent=[0-9]* fullsuite=[0-9]* long=[0-9]* stuck=[0-9]* toomany=[0-9]* abandoned=[0-9]*$' "$TD/sum")"
# cleanup and check
for _p in $PIDS; do pkill -KILL -P "$_p" 2>/dev/null; kill -KILL "$_p" 2>/dev/null; wait "$_p" 2>/dev/null; done
PIDS=""
sleep 0.5
_left=0
for _d in /proc/[0-9]*; do
  if [ "$(readlink "$_d/cwd" 2>/dev/null | grep -c "^$TD/wt/")" = 1 ]; then _left=$((_left + 1)); fi
done
_chk "no process of the self-test survives" 0 "$_left"
if [ "$_fail" -eq 0 ]; then echo "lot-watch --self-test: OK"; exit 0; fi
echo "lot-watch --self-test: $_fail FAILURE(S)"; exit 1
