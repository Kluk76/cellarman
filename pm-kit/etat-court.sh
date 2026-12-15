#!/usr/bin/env bash
# etat-court.sh — a COMPACT build state (<= 2 KB), generated at call time, without the PM.
#
# It is NOT a state file: nothing is written, nothing is versioned. A written copy would go
# stale in the reassuring direction. Everything is re-read at call time from the sources:
# the claims file and, optionally, the build plan. It does not replace the PM; the PM wins.
#
# It answers "what is alive right now?" in two blocks:
#   - live claims (last row per slug is open|restated), youngest first, age recomputed
#     from the row's date; older than PF_CLAIM_STALE_DAYS => "verify still alive";
#   - plan items carrying PF_STATE_INPROGRESS_MARKER (only when PF_STATE_PLAN_FILE is set).
#
# USAGE   etat-court.sh [--conf <profile>] [--claim-max-age N] | --self-test | --help
# EXIT    0 ok · 3 a declared source is missing (says which) · 64 usage
# PROFILE PF_CLAIMS_FILE (default claude-brain/CLAIMS.tsv), PF_CLAIM_STALE_DAYS (default 3),
#         PF_STATE_PLAN_FILE (default empty = no plan block), PF_STATE_INPROGRESS_MARKER
#         (default "IN PROGRESS"). Paths are repo-relative. No profile found => the defaults.
# Portable: bash 3.2, POSIX awk (mawk ok), no GNU date -d, no sed -i, no grep -P.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
set -u

MAX_BYTES=2048
KIT_DIR="$(cd "$(dirname "$0")" && pwd)"
TODAY="${ETAT_TODAY:-$(date -u +%Y-%m-%d)}"
CONF_ARG=""
MAXAGE_ARG=""
TMP=""

cleanup() { [ -n "$TMP" ] && rm -rf "$TMP"; return 0; }
trap cleanup EXIT; trap 'exit 143' TERM; trap 'exit 130' INT

usage() {
    cat <<'EOF'
etat-court.sh — compact build state (<= 2 KB), re-read from the sources at call time.
  (no option)           print the state
  --conf <profile>      profile to read (default: the usual discovery)
  --claim-max-age N     beyond N days a claim reads "verify still alive" (default PF_CLAIM_STALE_DAYS, else 3)
  --self-test           build a fake repository and prove each behaviour
  --help                this text
Exit: 0 ok · 3 source missing · 64 usage. Does not replace the PM; the PM wins.
EOF
}

# ---- profile ------------------------------------------------------------------------
load_profile() {
    REPO_ROOT=""
    # shellcheck disable=SC1091
    . "$KIT_DIR/kernel/profile-lib.sh"
    pm_repo_root || { echo "etat-court: not inside a git repository (set PM_REPO_ROOT)" >&2; return 1; }
    PF_CLAIMS_FILE="claude-brain/CLAIMS.tsv"; PF_CLAIM_STALE_DAYS="3"
    PF_STATE_PLAN_FILE=""; PF_STATE_INPROGRESS_MARKER="IN PROGRESS"
    if pm_find_profile "$CONF_ARG"; then
        # shellcheck disable=SC1090
        REPO_ROOT="$REPO_ROOT" KIT_DIR="$KIT_DIR" . "$CONF" 2>/dev/null || true
    elif [ -n "$CONF_ARG" ]; then
        echo "etat-court: profile not found: $CONF_ARG" >&2; return 64
    fi
    MAXAGE="${MAXAGE_ARG:-${PF_CLAIM_STALE_DAYS:-3}}"
    return 0
}

# ---- sections -> temporary files ----------------------------------------------------
build_sections() {
    local claims="$REPO_ROOT/$PF_CLAIMS_FILE" plan=""
    [ -n "$PF_STATE_PLAN_FILE" ] && plan="$REPO_ROOT/$PF_STATE_PLAN_FILE"
    if [ ! -f "$claims" ]; then echo "SOURCE MISSING: $PF_CLAIMS_FILE" >&2; return 3; fi
    if [ -n "$plan" ] && [ ! -f "$plan" ]; then echo "SOURCE MISSING: $PF_STATE_PLAN_FILE" >&2; return 3; fi

    # Claims: last row per slug (open|restated|closed|abandoned); live if open|restated; age recomputed.
    awk -F'\t' -v today="$TODAY" -v maxage="$MAXAGE" '
    function jdn(s,   y,m,d,a,yy,mm) {
        y = substr(s,1,4)+0; m = substr(s,6,2)+0; d = substr(s,9,2)+0
        a = int((14-m)/12); yy = y+4800-a; mm = m+12*a-3
        return d + int((153*mm+2)/5) + 365*yy + int(yy/4) - int(yy/100) + int(yy/400) - 32045
    }
    /^#/ || NF < 6 { next }
    $1 ~ /^(open|restated|closed|abandoned)$/ && $2 ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/ {
        if (!($4 in seen)) { n++; order[n] = $4; seen[$4] = 1 }
        # a union merge can put an old row AFTER a newer one: the date decides,
        # the file order only breaks a tie.
        else if ($2 < dt[$4]) next
        st[$4]=$1; dt[$4]=$2; dev[$4]=$3; it[$4]=$6
    }
    END {
        for (i = 1; i <= n; i++) {
            s = order[i]
            if (st[s] != "open" && st[s] != "restated") continue
            age = jdn(today) - jdn(dt[s])
            if (age < 0) age = 0
            intent = it[s]; if (length(intent) > 60) intent = substr(intent,1,60) "~"
            tag = (age > maxage) ? "verify still alive" : "alive"
            printf "%d\t%d\t%s [%s] %dd %s: %s\n", age, i, s, dev[s], age, tag, intent
        }
    }' "$claims" | sort -n -k1,1 -k2,2n | cut -f3- > "$TMP/claims"

    : > "$TMP/plan"
    if [ -n "$plan" ]; then
        grep -F -- "$PF_STATE_INPROGRESS_MARKER" "$plan" | awk '
            { sub(/^[ \t]*[-*][ \t]+/, ""); l = $0; if (length(l) > 100) l = substr(l,1,100) "~"; print l }' > "$TMP/plan"
    fi
    return 0
}

# ---- header ---------------------------------------------------------------------------
header() {
    local sha behind fh age gc mt now
    sha="$(git -C "$REPO_ROOT" rev-parse --short HEAD 2>/dev/null || echo '?')"
    if git -C "$REPO_ROOT" rev-parse --verify -q "$UP_REF" >/dev/null 2>&1; then
        behind="behind $UP_REF: $(git -C "$REPO_ROOT" rev-list --count "HEAD..$UP_REF" 2>/dev/null || echo '?') commit(s)"
    else
        behind="behind $UP_REF: unknown ($UP_REF absent)"
    fi
    gc="$(git -C "$REPO_ROOT" rev-parse --git-common-dir 2>/dev/null || true)"
    case "$gc" in /*) ;; ?*) gc="$REPO_ROOT/$gc" ;; esac
    fh="fetch: never read"
    if [ -n "$gc" ] && [ -f "$gc/FETCH_HEAD" ]; then
        mt="$(stat -c %Y "$gc/FETCH_HEAD" 2>/dev/null || stat -f %m "$gc/FETCH_HEAD" 2>/dev/null || true)"
        now="$(date +%s)"
        if [ -n "$mt" ]; then
            age=$(( (now - mt) / 60 ))
            if [ "$age" -ge 120 ]; then fh="last fetch $((age / 60)) h ago"; else fh="last fetch $age min ago"; fi
        fi
    fi
    printf 'STATE %s UTC · HEAD %s · %s · %s\n' "$(date -u '+%Y-%m-%d %H:%M')" "$sha" "$behind" "$fh"
    printf 'Does not replace the PM; the PM wins.\n'
}

# Append a block (title + lines) within the budget; "... N more" is never silent.
emit_section() {
    local title="$1" file="$2" cap="$3" total shown=0 line need
    total="$(wc -l < "$file" | tr -d ' ')"
    if [ "$total" -eq 0 ]; then
        OUT="$OUT$title: none
"; return
    fi
    OUT="$OUT$title ($total):
"
    while IFS= read -r line; do
        need=$(( $(printf '%s' "$OUT  $line
" | wc -c) + 24 ))   # 24 = room for the "... N more" line
        if [ "$need" -gt "$cap" ]; then break; fi
        OUT="$OUT  $line
"
        shown=$((shown + 1))
    done < "$file"
    if [ "$shown" -lt "$total" ]; then
        OUT="$OUT  ... $((total - shown)) more
"
    fi
}

run() {
    TMP="$(mktemp -d 2>/dev/null || mktemp -d -t etatcourt)"
    UP_REF="${PF_UPSTREAM:-origin/main}"
    build_sections || return 3
    OUT="$(header)
"
    emit_section "Live claims" "$TMP/claims" $((MAX_BYTES - 400))
    if [ -n "$PF_STATE_PLAN_FILE" ]; then
        emit_section "Plan items $PF_STATE_INPROGRESS_MARKER" "$TMP/plan" "$MAX_BYTES"
    fi
    printf '%s' "$OUT"
    return 0
}

# ---- self-test ------------------------------------------------------------------------
self_test() {
    local d out rc fails=0 b i
    d="$(mktemp -d 2>/dev/null || mktemp -d -t etatst)"
    TMP="$d"
    mkdir -p "$d/claude-brain"
    git -C "$d" init -q 2>/dev/null
    git -C "$d" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init 2>/dev/null
    printf '# header\nstatus\tdate\tdev\tslug\tsurfaces\tintent\tsession\n' > "$d/claude-brain/CLAIMS.tsv"
    {
        printf 'open\t2026-11-05\tk\tforty\ta.sh\tIntent forty\ts1\n'
        printf 'open\t2026-12-14\tk\tfresh\ta.sh\tIntent fresh\ts1\n'
        printf 'open\t2026-12-01\tk\told\tb.sh\tIntent old\ts1\n'
        printf 'open\t2026-12-01\tk\tcloseme\tc.sh\tIntent close\ts1\n'
        printf 'closed\t2026-12-02\tk\tcloseme\tc.sh\tdone\ts1\n'
        printf 'open\t2026-12-01\tk\tdropme\td.sh\tIntent drop\ts1\n'
        printf 'abandoned\t2026-12-03\tk\tdropme\t\tabandoned\ts1\n'
        printf 'closed\t2026-12-08\tk\tunion\te.sh\tdone\ts1\n'
        printf 'open\t2026-12-07\tk\tunion\te.sh\told row replaced by union\ts1\n'
        printf 'closed\t2026-12-09\tk\treopened\tf.sh\tdone\ts1\n'
        printf 'open\t2026-12-09\tk\treopened\tf.sh\tIntent reopened\ts1\n'
    } >> "$d/claude-brain/CLAIMS.tsv"
    {
        echo '# plan'
        echo '- 1.1 `first` - S · IN PROGRESS · see notes'
        echo '- 1.2 `second` - S · IN PROGRESS'
        echo '- 1.3 `third` - S · DONE'
    } > "$d/claude-brain/PLAN.md"
    printf 'PF_STATE_PLAN_FILE="claude-brain/PLAN.md"\n' > "$d/with-plan.conf"
    : > "$d/no-plan.conf"

    chk() { # name, fixed pattern, expected (1 present / 0 absent)
        if printf '%s' "$out" | grep -F -q -- "$2"; then [ "$3" = 1 ] || { echo "FAIL $1"; fails=$((fails+1)); return; }
        else [ "$3" = 0 ] || { echo "FAIL $1"; fails=$((fails+1)); return; }; fi
        echo "ok   $1"
    }
    run_it() { out="$(PM_REPO_ROOT="$d" ETAT_TODAY=2026-12-15 bash "$0" --conf "$d/$1" 2>&1)"; rc=$?; }

    run_it with-plan.conf
    [ "$rc" = 0 ] || { echo "FAIL exit code $rc"; fails=$((fails+1)); }
    chk "fresh claim is alive" "fresh [k] 1d alive" 1
    chk "old claim reads verify still alive" "old [k] 14d verify still alive" 1
    chk "old claim is never plain alive" "old [k] 14d alive" 0
    if [ "$(printf '%s' "$out" | grep -n -F -e 'fresh [k]' | cut -d: -f1)" -lt "$(printf '%s' "$out" | grep -n -F -e 'forty [k]' | cut -d: -f1)" ]; then echo "ok   youngest first"; else echo "FAIL youngest first"; fails=$((fails+1)); fi
    chk "closed claim absent" "closeme" 0
    chk "abandoned claim absent" "dropme" 0
    chk "old open row after a close (union) absent" "union [k]" 0
    chk "reopened the same week is alive" "reopened [k] 6d" 1
    chk "in-progress item shown" "1.1 \`first\`" 1
    chk "item without the marker absent" "1.3" 0
    chk "plan block titled with the marker" "Plan items IN PROGRESS (2)" 1

    run_it no-plan.conf
    chk "no plan key => no plan block" "Plan items" 0
    [ "$rc" = 0 ] || { echo "FAIL exit code without plan $rc"; fails=$((fails+1)); }

    for i in $(seq 1 80); do
        printf 'open\t2026-12-14\tk\tmany-%s\tx\tIntent number %s\ts1\n' "$i" "$i" >> "$d/claude-brain/CLAIMS.tsv"
    done
    run_it with-plan.conf
    b="$(printf '%s' "$out" | wc -c | tr -d ' ')"
    if [ "$b" -le "$MAX_BYTES" ]; then echo "ok   output bounded ($b bytes)"; else echo "FAIL output $b bytes > $MAX_BYTES"; fails=$((fails+1)); fi
    chk "cut is announced" "more" 1

    rm "$d/claude-brain/PLAN.md"
    run_it with-plan.conf
    if [ "$rc" = 3 ]; then echo "ok   missing declared plan => 3"; else echo "FAIL missing plan rc=$rc"; fails=$((fails+1)); fi
    chk "names the missing source" "SOURCE MISSING: claude-brain/PLAN.md" 1
    rm -f "$d/claude-brain/CLAIMS.tsv"
    run_it no-plan.conf
    if [ "$rc" = 3 ]; then echo "ok   missing claims => 3"; else echo "FAIL missing claims rc=$rc"; fails=$((fails+1)); fi
    if [ "$fails" = 0 ]; then echo "SELF-TEST OK"; return 0; fi
    echo "SELF-TEST FAILED ($fails)"; return 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --self-test) self_test; exit $? ;;
        --conf) [ -n "${2:-}" ] || { echo "etat-court: --conf needs a path" >&2; exit 64; }
                CONF_ARG="$2"; shift 2 ;;
        --claim-max-age)
            case "${2:-}" in ''|*[!0-9]*) echo "etat-court: --claim-max-age needs an integer" >&2; exit 64 ;; esac
            MAXAGE_ARG="$2"; shift 2 ;;
        *) echo "etat-court: unknown option: $1" >&2; usage >&2; exit 64 ;;
    esac
done
load_profile; _lrc=$?
[ "$_lrc" = 0 ] || exit "$_lrc"
run
exit $?
