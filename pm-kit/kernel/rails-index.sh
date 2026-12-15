#!/usr/bin/env bash
# rails-index.sh — mines the PM's always-read index for rails whose violation
# surface can be NAMED (a table, a file, a column, a symbol) and keys them by
# that name in a TSV a pre-flight can grep. Portable kernel: carries no
# project nouns — see profiles/*.conf for those, and the profile-discovery
# block below (copied verbatim from pm-preflight.sh so the two tools resolve
# the SAME profile, deterministically, from the same cwd).
#
# WHY THIS EXISTS
#   The PM's always-read index recalls a rail ASSOCIATIVELY: it re-reads ~34 Kb
#   of arc prose hoping to recognise that a rail applies to whatever a build is
#   about to touch. That is fragile, and it is what saturates the index. This
#   tool replaces recall-by-association with recall-by-ADDRESS: a rail keyed
#   on the artefact it protects is found because the build touched that
#   artefact, not because someone read far enough to remember it.
#
# WHAT IT DOES (two phases)
#   1. EXTRACTION — reads the PM index's arc bullet lines (lines starting
#      "- "), splits each on its severity markers (one arc line usually names
#      SEVERAL distinct rails), and for each resulting fragment records every
#      backtick-quoted artefact it names: a table, a table.column, a file, or
#      a function().
#   2. EXPANSION — a rail posed on a TABLE must also fire for every VIEW that
#      reads it, directly or transitively (a view-of-a-view is still in
#      scope). This is the condition that makes the tool worth shipping: miss
#      it and a fast recall becomes a MISSED recall. The dependency graph is a
#      profile-owned, cached probe (the kernel does not know how your
#      database or build system is reached) — --refresh-graph regenerates it; without a cache
#      AND without --refresh-graph, expansion is visibly UNMEASURED, never a
#      silent green.
#
# OUTPUT
#   PF_RAILS_OUTPUT (state/RAILS-BY-ARTEFACT.tsv), 5 tab-separated columns:
#     artefact <TAB> severity <TAB> rail (<=~300c) <TAB> source (file#line) <TAB> origin (direct|via:<parent>|column:<col>)
#   Generated + gitignored — every clone rebuilds it; never a merge surface.
#
# EXIT CODES
#   0  generated, expansion measured (cache used or freshly refreshed), or
#      expansion not declared at all (neither PF_ARTEFACT_EXPAND nor
#      PF_ARTEFACT_GRAPH_CACHE is set: printed as n/a, there is nothing to measure)
#   1  generated, but a DECLARED expansion is UNMEASURED (no cache,
#      --refresh-graph not given, or the refresh probe failed) — direct rails
#      are still correct, transitive (via:) rows are simply absent; said
#      loudly, not silently
#   2  STOP — a declared input is unreadable, so the table was NOT generated:
#      a PF_RAILS_EXTRA_CORPUS pattern that matches no file, or no usable
#      severity marker
#   3  DID NOT RUN — no profile, a bad argument, a required profile variable
#      missing, the index file absent, or the output directory not writable.
#      0 and 1 are results; 2 is a finding; 3 means nothing was attempted.
#
# USAGE
#   rails-index.sh                    # (re)generate from the cached graph, or
#                                      # UNMEASURED-expansion if no cache exists
#   rails-index.sh --refresh-graph    # + re-pull the view-dependency graph first
#   rails-index.sh --conf <path>      # explicit profile (see discovery below)
#
# DESIGN CONSTRAINTS (same as pm-preflight.sh, see its header)
#   - bash 3.2 (macOS) as well as bash 5 (Linux). No associative arrays, no
#     mapfile, no ${x,,}, no grep -P. (awk's arrays ARE fine — that limitation
#     is bash's, not awk's, and the closure/BFS step below leans on awk for
#     exactly this reason.)
#   - MUST NOT write outside $TMPDIR and the declared output/cache paths.
#   - MUST distinguish "measured and clean" from "could not measure" — see the
#     UNMEASURED banner in the expansion phase.
# Started by another shell (zsh, sh)? These scripts use bash-only expansions
# (e.g. ${VAR:+-flag "$VAR"} word-splitting) — re-exec under bash, never degrade.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
set -u

# ── locate (verbatim copy of pm-preflight.sh's discovery block — the two
#    tools MUST resolve the same repo root and the same profile from the same
#    cwd, or a rail extracted under one profile could be graded under another) ──
KIT_DIR="$(cd "$(dirname "$0")" && pwd)"
CONF=""

if [ -n "${PM_REPO_ROOT:-}" ]; then
  REPO_ROOT="$PM_REPO_ROOT"
elif REPO_ROOT="$(git -C "$(pwd)" rev-parse --show-toplevel 2>/dev/null)" && [ -n "$REPO_ROOT" ]; then
  :
else
  REPO_ROOT="$(cd "$KIT_DIR/../../.." && pwd)"
  echo "rails-index: WARNING no \$PM_REPO_ROOT and cwd is not inside a git repo — falling back to the kernel's grandparent-of-grandparent ($REPO_ROOT). This is only correct if the kernel still lives at <repo>/claude-brain/pm-kit/kernel/." >&2
fi

REFRESH_GRAPH=0

while [ $# -gt 0 ]; do
  case "$1" in
    --conf)           [ $# -ge 2 ] && [ -n "$2" ] || { echo "rails-index: --conf needs a value" >&2; exit 3; }; CONF="$2"; shift 2 ;;
    --refresh-graph)  REFRESH_GRAPH=1; shift ;;
    -h|--help)        awk 'NR==1{next} /^#/{print;next} {exit}' "$0"; exit 0 ;;
    *) echo "rails-index: unknown arg '$1'" >&2; exit 3 ;;
  esac
done

# ── profile discovery (identical order to pm-preflight.sh) ─────────────────
if [ -z "$CONF" ] && [ -n "${PM_PROFILE:-}" ]; then
  if [ -f "$PM_PROFILE" ]; then
    CONF="$PM_PROFILE"
  elif [ -f "$REPO_ROOT/claude-brain/pm-kit/profiles/$PM_PROFILE.conf" ]; then
    CONF="$REPO_ROOT/claude-brain/pm-kit/profiles/$PM_PROFILE.conf"
  fi
fi
if [ -z "$CONF" ] && [ -d "$REPO_ROOT/claude-brain/pm-kit/profiles" ]; then
  N=$(find "$REPO_ROOT/claude-brain/pm-kit/profiles" -maxdepth 1 -name '*.conf' 2>/dev/null | wc -l | tr -d ' ')
  [ "$N" = 1 ] && CONF=$(find "$REPO_ROOT/claude-brain/pm-kit/profiles" -maxdepth 1 -name '*.conf')
fi
if [ -z "$CONF" ]; then
  N=$(find "$KIT_DIR" -maxdepth 1 -name '*.conf' 2>/dev/null | wc -l | tr -d ' ')
  [ "$N" = 1 ] && CONF=$(find "$KIT_DIR" -maxdepth 1 -name '*.conf')
fi

if [ -n "$CONF" ] && [ ! -f "$CONF" ]; then
  echo "rails-index: NOT RUN — --conf '$CONF' does not exist (a profile named explicitly is never replaced by discovery)." >&2
  exit 3
fi
if [ -z "$CONF" ] || [ ! -f "$CONF" ]; then
  echo "rails-index: NOT RUN — no profile found (--conf, \$PM_PROFILE, a single claude-brain/pm-kit/profiles/*.conf, or a single kernel/*.conf). This kernel carries no project nouns of its own and cannot run without one." >&2
  exit 3
fi

# shellcheck disable=SC1090
. "$CONF"

: "${INDEX_REL:=${PF_PM_INDEX:-}}"
: "${EXTRA_CORPUS:=${PF_RAILS_EXTRA_CORPUS:-}}"
: "${TABLE_RE:=${PF_ARTEFACT_TABLE_RE:-}}"
# File-extension classifier. UNLIKE TABLE_RE this carries a DEFAULT — the list
# below is exactly what was hardcoded in classify() until 2026-08-10, so a
# profile that says nothing keeps its previous output to the byte. A project
# whose artefacts include other families (here: `*.cron`) widens it in ITS
# profile; the portable kernel stays free of house conventions.
# ⚠️ Anchored with $ and matched against the whole candidate — keep it that way,
# an unanchored variant would classify `foo.php.bak` as a file.
# Write `[.]`, NOT `\.`: this value travels through `awk -v`, which interprets the
# escape sequences of its argument, and `\.` is not a defined awk escape, so some
# implementations turn it into a bare `.` (any character). `[.]` is strictly
# equivalent and immune.
: "${FILE_RE:=${PF_ARTEFACT_FILE_RE:-[.](php|js|sh|css|sql|ts|py|md|json|yml|yaml)$}}"
: "${SEVERITY_MARKERS:=${PF_SEVERITY_MARKERS:-}}"
: "${TRUNC:=${PF_RAILS_TRUNCATE:-300}}"
: "${OUTPUT_REL:=${PF_RAILS_OUTPUT:-}}"
: "${GRAPH_CACHE_REL:=${PF_ARTEFACT_GRAPH_CACHE:-}}"
: "${EXPAND_CMD:=${PF_ARTEFACT_EXPAND:-}}"
: "${MAX_ITER:=${PF_ARTEFACT_EXPAND_MAX_ITER:-25}}"

if [ -z "$INDEX_REL" ]; then
  echo "rails-index: NOT RUN — profile '$CONF' does not define PF_PM_INDEX — nothing names the corpus to mine." >&2
  exit 3
fi
if [ -z "$TABLE_RE" ]; then
  echo "rails-index: NOT RUN — profile '$CONF' does not define PF_ARTEFACT_TABLE_RE." >&2
  exit 3
fi
if [ -z "$SEVERITY_MARKERS" ]; then
  echo "rails-index: NOT RUN — profile '$CONF' does not define PF_SEVERITY_MARKERS." >&2
  exit 3
fi
if [ -z "$OUTPUT_REL" ]; then
  echo "rails-index: NOT RUN — profile '$CONF' does not define PF_RAILS_OUTPUT." >&2
  exit 3
fi

cd "$REPO_ROOT" || { echo "rails-index: cannot cd $REPO_ROOT" >&2; exit 3; }

INDEX_ABS="$REPO_ROOT/$INDEX_REL"
OUTPUT="$REPO_ROOT/$OUTPUT_REL"
# Empty stays EMPTY: "$REPO_ROOT/" is a directory, and `[ -s dir ]` is true — an
# unconfigured cache used to read as a present one and print "MEASURED".
GRAPH_CACHE=""
[ -n "$GRAPH_CACHE_REL" ] && GRAPH_CACHE="$REPO_ROOT/$GRAPH_CACHE_REL"

if [ ! -f "$INDEX_ABS" ]; then
  echo "rails-index: NOT RUN — PF_PM_INDEX names '$INDEX_REL', which does not exist at $INDEX_ABS." >&2
  exit 3
fi

# mktemp -d: a predictable $TMPDIR/rails-index.$$ can be pre-created by someone else.
TMP="$(mktemp -d "${TMPDIR:-/tmp}/rails-index.XXXXXX")" || exit 3
trap 'rm -rf "$TMP"' EXIT; trap 'exit 143' TERM; trap 'exit 130' INT

# ── corpus list: the index, THEN every file PF_RAILS_EXTRA_CORPUS declares ───
#    WHY THIS EXISTS (measured 2026-08-10). The miner read the index and ONLY
#    the index, while the index itself routes by domain into register files
#    that carry the bulk of the rails. On this profile that left 105 KB of
#    rails unreachable BY ARTEFACT — and the failure mode is the worst one
#    available: a grep of the TSV that finds nothing is indistinguishable from
#    a true zero, so the tool built to enforce rails returned a PERMANENT
#    GREEN for every artefact documented only in a register. Caught live: a
#    consult grepped `customers`, got zero rows, and the rail on that exact
#    column was sitting in the register the whole time. It was surfaced only
#    because the index happened to carry a duplicate — luck, not routing.
#    A declared corpus that resolves to NOTHING is a STOP, never a skip: the
#    entire point is that silence must not read as coverage.
CORPUS_LIST="$TMP/corpora.txt"
: > "$CORPUS_LIST"
printf '%s\n' "$INDEX_REL" >> "$CORPUS_LIST"

if [ -n "$EXTRA_CORPUS" ]; then
  printf '%s\n' "$EXTRA_CORPUS" | while IFS= read -r CL; do
    # strip comments + surrounding blanks; blank lines are documentary
    CL="${CL%%#*}"
    CL=$(printf '%s' "$CL" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    [ -z "$CL" ] && continue
    # glob expansion is deliberate (a profile may name a directory of
    # registers). Each whitespace-separated PATTERN is resolved on its own:
    # `set -f` keeps the list itself from expanding, `set +f` expands one
    # pattern at a time — so a line naming two patterns where only one
    # resolves still reports the other (a per-LINE flag let it vanish).
    set -f
    for PAT in $CL; do
      set +f
      MATCHED=0
      for P in $PAT; do
        if [ -f "$REPO_ROOT/$P" ]; then
          printf '%s\n' "$P" >> "$CORPUS_LIST"
          MATCHED=1
        fi
      done
      set -f
      if [ "$MATCHED" = 0 ]; then
        printf 'rails-index: STOP — PF_RAILS_EXTRA_CORPUS names "%s", which matches no file under %s. A declared corpus that cannot be read must not silently shrink the index.\n' \
          "$PAT" "$REPO_ROOT" >> "$TMP/corpus.err"
      fi
    done
    set +f
  done
fi

if [ -s "$TMP/corpus.err" ]; then
  cat "$TMP/corpus.err" >&2
  exit 2
fi

# ── markers file: profile order is documentary; re-sort longest-byte-first so
#    a 🔴🔴🔴 fragment is never mis-split by an earlier, shorter 🔴 pass ────────
: > "$TMP/markers-raw.tsv"
printf '%s\n' "$SEVERITY_MARKERS" | while IFS= read -r ML; do
  [ -z "$ML" ] && continue
  MK="${ML%%|*}"; LV="${ML#*|}"
  [ -z "$MK" ] && continue
  BYTES=$(printf '%s' "$MK" | wc -c | tr -d ' ')
  printf '%s\t%s\t%s\n' "$BYTES" "$MK" "$LV" >> "$TMP/markers-raw.tsv"
done
sort -t "$(printf '\t')" -k1,1nr "$TMP/markers-raw.tsv" | cut -f2,3 > "$TMP/markers.tsv"

if [ ! -s "$TMP/markers.tsv" ]; then
  echo "rails-index: STOP — PF_SEVERITY_MARKERS produced zero usable marker(s)." >&2
  exit 2
fi

# ══ PHASE 1 — EXTRACTION ════════════════════════════════════════════════════
cat > "$TMP/extract.awk" << 'AWK_EOF'
function classify(c) {
  if (c ~ FILE_RE)                               return "file"
  if (c ~ /^[A-Za-z_][A-Za-z0-9_]*\(\)$/)        return "symbol"
  if (c ~ TABLE_RE)                              return "table"
  if (c ~ /^[A-Za-z0-9_]+\.[A-Za-z0-9_]+$/)      return "column"
  return ""
}

# cut_chars(s, n) — the first n characters of s, never ending inside a UTF-8
# character. Under gawk in a UTF-8 locale substr() already counts characters; under
# mawk or LC_ALL=C it counts BYTES, and a cut at byte n can leave the first bytes of
# a multi-byte character, which is invalid UTF-8 in the output table. In byte mode
# (detected by the length of the 4-byte badge) an incomplete trailing sequence is
# dropped, so the cut lands on a character boundary in every awk and locale.
function cut_chars(s, n,   cut, len, i, c, need) {
  cut = substr(s, 1, n)
  if (length(BADGE) == 1) return cut          # character mode: nothing to repair
  len = length(cut); i = len
  while (i > 0 && (substr(cut, i, 1) in CONTBYTE)) i--
  if (i > 0 && (substr(cut, i, 1) in LEADLEN)) {
    need = LEADLEN[substr(cut, i, 1)]
    if (len - i + 1 < need) cut = substr(cut, 1, i - 1)
  }
  return cut
}

# head_prefix_ok(s) — TRUE iff s (everything in the record BEFORE a candidate
# marker occurrence) reduces to nothing once leading whitespace, dashes,
# asterisks (markdown bold-open) and the leading DECORATION BADGES (🆕, ⚖️) are
# stripped, in any order, repeatedly. That is "the marker sits at the record's
# head" — the ONLY other context (see tag_markers below) that lets a marker open
# a fragment.
function head_prefix_ok(s,   changed) {
  changed = 1
  while (changed) {
    changed = 0
    if (sub(/^[ \t]+/, "", s)) changed = 1
    if (sub(/^-+/,     "", s)) changed = 1
    if (sub(/^\*+/,    "", s)) changed = 1
    # index()/length() on the SAME byte string in whichever mode this awk runs
    # (chars under gawk+UTF-8, bytes under mawk / LC_ALL=C): comparing
    # substr(s,1,1) to a 4-byte badge only works in char mode.
    if (index(s, BADGE) == 1) { s = substr(s, length(BADGE) + 1); changed = 1 }
    if (index(s, BADGE_RULING) == 1) { s = substr(s, length(BADGE_RULING) + 1); changed = 1 }
  }
  return (s == "")
}

# tag_markers(buf) — 2026-08-19 ruling: severity binds to the HEAD marker of a
# fragment, never to an inline occurrence. Measured that day: 780 `⛔` sat
# INLINE in house prose ("⛔ never X" = emphasis, not a classification) and
# the OLD unconditional gsub (any marker, anywhere, splits+reclassifies)
# turned every one of them into a fresh STOP fragment — P8 saturated (11
# blocking on a single touched file) on records whose AUTHOR never wrote a
# head-of-bullet ⛔. A marker only opens a fragment (and sets its level) at
# TWO positions: (a) the record's head — see head_prefix_ok — or (b)
# immediately after the house separator " · " (a literal space, U+00B7
# MIDDLE DOT, space) that joins several rails onto one inherited bullet line.
# Every other occurrence is prose: the glyph stays in the fragment's text,
# unsplit, unreclassified. A record with no head marker still defaults to
# INFO — unchanged from before this ruling. Same mechanism also happens to
# fix the backtick-desync self-check finding from the previous pass
# (outillage-temps-bancs-et-hooks.md#39): a `⛔` sitting INSIDE a backtick-
# quoted literal is neither at the head nor after " · ", so it no longer
# splits the fragment and no longer shifts backtick parity for the rest of
# the record — verified below.
function tag_markers(buf,   out, rest, mstart, mlen, mtext, prefix, before, lvl) {
  if (MARKRE == "") return buf
  out = ""
  rest = buf
  while ((mstart = match(rest, MARKRE)) > 0) {
    mlen   = RLENGTH
    mtext  = substr(rest, mstart, mlen)
    prefix = substr(rest, 1, mstart - 1)
    before = out prefix
    if (head_prefix_ok(before)) {
      lvl = levelOf[mtext]
      out = out prefix "\001" lvl "\002"
    } else if (length(before) >= length(SEP) && substr(before, length(before) - length(SEP) + 1) == SEP) {
      lvl = levelOf[mtext]
      out = out prefix "\001" lvl "\002"
    } else {
      out = out prefix mtext
    }
    rest = substr(rest, mstart + mlen)
  }
  return out rest
}

# process_record() mines ONE rail record — a top-level "- " bullet line plus
# every indented line that follows it, joined into a single buffer BEFORE
# marker-splitting. This is what fixes continuation-line blindness (measured
# 2026-08-11 and again 2026-08-18: a rail written as an indented continuation,
# 2+ spaces, no leading "- ", produced ZERO index rows even though its
# backtick-quoted artefacts satisfied FILE_RE/TABLE_RE — the miner read only
# the record's FIRST line). Every key mined from the record — whichever
# physical line inside it the backticks sat on — is still anchored to
# head_fnr, the record's FIRST line, so the per-file FNR anchoring a human
# opens to jump straight to source stays intact (unchanged anchor FORMAT,
# `SRC#FNR`; only the FNR chosen changed from "this line" to "the record's
# head line").
#
# Independently of the mined keys, the SAME call also runs the self-check
# (below): a record whose raw joined text names a backtick token that matches
# FILE_RE or TABLE_RE by itself — checked directly, NOT by re-using
# classify()'s dispatch, so a bug in classify() cannot also blind the check
# that is supposed to catch it — but which produced zero mined rows, prints a
# WARN. This is MEASURED reporting only: it never changes total_rows and
# never changes the tool's exit code.
function process_record(buf, head_fnr,
    line, lvl, txt, p, n, i, s, p1, p2, rest, content, cls, nart, rtext,
    dot, parent, rec_rows, tok_s, tok_p1, tok_p2, tok_rest, tok_content,
    art_list, seen) {
  total_lines++
  line = tag_markers(buf)
  n = split(line, frags, "\001")
  rec_rows = 0
  for (i = 1; i <= n; i++) {
    if (i == 1) {
      lvl = "INFO"; txt = frags[1]
    } else {
      p = index(frags[i], "\002")
      if (p == 0) { lvl = "INFO"; txt = frags[i] }
      else { lvl = substr(frags[i], 1, p - 1); txt = substr(frags[i], p + 1) }
    }
    if (txt == "") continue
    total_frags++

    s = txt
    nart = 0
    while ((p1 = index(s, "`")) > 0) {
      rest = substr(s, p1 + 1)
      p2 = index(rest, "`")
      if (p2 == 0) break
      content = substr(rest, 1, p2 - 1)
      s = substr(rest, p2 + 1)
      if (content == "") continue
      cls = classify(content)
      if (cls != "") {
        nart++
        rec_rows++
        rtext = txt
        gsub(/\t/, " ", rtext)
        if (length(rtext) > TRUNC) rtext = cut_chars(rtext, TRUNC) "…"
        printf "%s\t%s\t%s\t%s#%d\tdirect\n", content, lvl, rtext, SRC, head_fnr
        total_rows++

        # A rail keyed on a COLUMN must ALSO be reachable from its TABLE, and
        # must inherit to the views that read that table. Both consumers key on
        # the TABLE name: the pre-flight matches artefacts EXACTLY ($1==cand),
        # and the expansion graph's edges are table→view. So a column-only key
        # is invisible from both sides. MEASURED: a build touching `customers`
        # printed "no rail keyed to any touched artefact" — a GREEN — while a
        # STOP rail on `customers.customer_no` sat in the same file, unreached.
        # 8 rails were in that state, 4 of them on
        # tables carrying no direct rail of their own, i.e. silently reachable
        # from nowhere. Emitting the parent row fixes lookup AND inheritance in
        # one place, because this row then enters the closure as a root.
        if (cls == "column") {
          dot = index(content, ".")
          parent = substr(content, 1, dot - 1)
          if (parent ~ TABLE_RE) {
            printf "%s\t%s\t%s\t%s#%d\tcolumn:%s\n", parent, lvl, rtext, SRC, head_fnr, content
            total_rows++
            parent_rows++
            rec_rows++
          }
        }
      }
    }
    if (nart == 0) frags_no_artefact++
  }

  # ── self-check (b): independent re-scan of the WHOLE raw record ──────────
  if (rec_rows == 0) {
    tok_s = buf
    art_list = ""
    delete seen
    while ((tok_p1 = index(tok_s, "`")) > 0) {
      tok_rest = substr(tok_s, tok_p1 + 1)
      tok_p2 = index(tok_rest, "`")
      if (tok_p2 == 0) break
      tok_content = substr(tok_rest, 1, tok_p2 - 1)
      tok_s = substr(tok_rest, tok_p2 + 1)
      if (tok_content == "") continue
      if ((tok_content ~ FILE_RE || tok_content ~ TABLE_RE) && !(tok_content in seen)) {
        seen[tok_content] = 1
        art_list = (art_list == "" ? tok_content : art_list ", " tok_content)
      }
    }
    if (art_list != "") {
      selfcheck_warns++
      printf "rails-index: WARN — record at %s#%d cites artefact-like tokens but indexed 0 keys: %s\n", \
        SRC, head_fnr, art_list > "/dev/stderr"
    }
  }
}

BEGIN {
  # Multi-byte literals are measured with length(), never assumed to be 1 / 3
  # "characters": the same file must classify identically under gawk UTF-8,
  # mawk and LC_ALL=C (a rail was STOP under one and INFO under another).
  BADGE = "🆕"
  # The ruling badge is U+2696 + U+FE0F (variation selector). BOTH code points:
  # stripping U+2696 alone leaves FE0F in the prefix, so head_prefix_ok() stays false.
  BADGE_RULING = "\342\232\226\357\270\217"
  SEP = " · "
  for (b = 128; b < 192; b++) CONTBYTE[sprintf("%c", b)] = 1
  for (b = 192; b < 224; b++) LEADLEN[sprintf("%c", b)] = 2
  for (b = 224; b < 240; b++) LEADLEN[sprintf("%c", b)] = 3
  for (b = 240; b < 248; b++) LEADLEN[sprintf("%c", b)] = 4
  nmarkers = 0
  MARKRE = ""
  while ((getline mline < MARKFILE) > 0) {
    if (mline == "") continue
    split(mline, mp, "\t")
    nmarkers++
    marker[nmarkers] = mp[1]
    mlevel[nmarkers] = mp[2]
    levelOf[mp[1]] = mp[2]
    MARKRE = (MARKRE == "" ? mp[1] : MARKRE "|" mp[1])
  }
  close(MARKFILE)
  total_lines = 0
  total_frags = 0
  frags_no_artefact = 0
  total_rows = 0
  parent_rows = 0
  selfcheck_warns = 0
  in_record = 0
  rec_buf = ""
  rec_head = 0
}

substr($0, 1, 2) == "- " {
  if (in_record) process_record(rec_buf, rec_head)
  in_record = 1
  rec_buf = $0
  rec_head = FNR
  next
}

# Continuation line: indented (1+ leading space/tab, then non-blank), and only
# while a record is open. Anything NOT indented (blank line, a heading, flush
# left prose) closes the record — it falls through to the catch-all rule below.
in_record && /^[ \t]+[^ \t]/ {
  rec_buf = rec_buf " " $0
  next
}

{
  if (in_record) {
    process_record(rec_buf, rec_head)
    in_record = 0
    rec_buf = ""
  }
}

END {
  if (in_record) process_record(rec_buf, rec_head)
  printf "EXTRACT-STATS\tarc_lines=%d\tfragments=%d\tfragments_no_artefact=%d\tbase_rows=%d\tcolumn_parent_rows=%d\tselfcheck_warns=%d\n", \
    total_lines, total_frags, frags_no_artefact, total_rows, parent_rows, selfcheck_warns > "/dev/stderr"
}
AWK_EOF

# One awk pass PER corpus, so column 4 (source) keeps naming the file#line a
# human can open — a merged pass would collapse FNR across files and every
# citation would point at the wrong line.
: > "$TMP/base.tsv"
: > "$TMP/extract.stats"
while IFS= read -r CORPUS_REL; do
  [ -z "$CORPUS_REL" ] && continue
  awk -v MARKFILE="$TMP/markers.tsv" -v TABLE_RE="$TABLE_RE" -v FILE_RE="$FILE_RE" -v TRUNC="$TRUNC" -v SRC="$CORPUS_REL" \
      -f "$TMP/extract.awk" "$REPO_ROOT/$CORPUS_REL" >> "$TMP/base.tsv" 2>> "$TMP/extract.stats"
  # Per-corpus row count: a corpus contributing ZERO rows is reported, never
  # inferred from a total. A register that stops matching (its bullets
  # reformatted, say) would otherwise vanish behind the index's own rows.
  CORPUS_ROWS=$(awk -F '\t' -v s="$CORPUS_REL" '$4 ~ ("^" s "#") {n++} END {print n+0}' "$TMP/base.tsv")
  printf 'CORPUS\t%s\trows=%d\n' "$CORPUS_REL" "$CORPUS_ROWS" >> "$TMP/extract.stats"
done < "$CORPUS_LIST"

cat "$TMP/extract.stats" >&2
BASE_ROWS=$(wc -l < "$TMP/base.tsv" | tr -d ' ')

# ══ PHASE 2 — EXPANSION (transitive view closure) ══════════════════════════
EXPANSION_MEASURED=0
EXPANSION_DECLARED=1
INHERITED_ROWS=0
: > "$TMP/inherited.tsv"

if [ "$REFRESH_GRAPH" = 1 ]; then
  if [ -z "$EXPAND_CMD" ]; then
    echo "rails-index: WARN — --refresh-graph given but profile defines no PF_ARTEFACT_EXPAND. Expansion UNMEASURED." >&2
  elif [ -z "$GRAPH_CACHE" ]; then
    echo "rails-index: WARN — --refresh-graph given but profile defines no PF_ARTEFACT_GRAPH_CACHE to store it in. Expansion UNMEASURED." >&2
  else
    mkdir -p "$(dirname "$GRAPH_CACHE")" || exit 3
    if GRAPH_OUT=$(eval "$EXPAND_CMD" 2>"$TMP/graph.err") && [ -n "$GRAPH_OUT" ]; then
      printf '%s\n' "$GRAPH_OUT" > "$GRAPH_CACHE"
      echo "rails-index: refreshed graph cache — $(wc -l < "$GRAPH_CACHE" | tr -d ' ') edge(s) → $GRAPH_CACHE_REL" >&2
    else
      echo "rails-index: WARN — --refresh-graph probe failed or returned nothing:" >&2
      sed 's/^/         /' "$TMP/graph.err" >&2
      echo "rails-index: falling back to any existing cache at $GRAPH_CACHE_REL, if present." >&2
    fi
  fi
fi

if [ -n "$GRAPH_CACHE" ] && [ -f "$GRAPH_CACHE" ] && [ -s "$GRAPH_CACHE" ]; then
  cat > "$TMP/expand.awk" << 'AWK_EOF'
BEGIN {
  FS = "\t"
  nedges = 0
  while ((getline gline < GRAPHFILE) > 0) {
    if (gline == "") continue
    split(gline, gp, "\t")
    if (gp[1] == "" || gp[2] == "") continue
    nedges++
    efrom[nedges] = gp[1]
    eto[nedges] = gp[2]
  }
  close(GRAPHFILE)
  rowid = 0
  bound_hits = 0
  inherited = 0
}

{
  rowid++
  root = $1; sev = $2; rail = $3; source = $4
  fn = 1
  frontier[1] = root
  depth = 0
  while (fn > 0 && depth < MAXITER) {
    newfn = 0
    for (i = 1; i <= fn; i++) {
      cur = frontier[i]
      for (e = 1; e <= nedges; e++) {
        if (efrom[e] == cur) {
          v = eto[e]
          key = rowid SUBSEP v
          if (!(key in visited)) {
            visited[key] = 1
            printf "%s\t%s\t%s\t%s\tvia:%s\n", v, sev, rail, source, cur
            inherited++
            newfn++
            newfrontier[newfn] = v
          }
        }
      }
    }
    fn = newfn
    for (i = 1; i <= fn; i++) frontier[i] = newfrontier[i]
    depth++
  }
  if (fn > 0 && depth >= MAXITER) {
    bound_hits++
    printf "rails-index: WARN — expansion depth bound (%d) reached for root '%s' — closure may be INCOMPLETE, raise PF_ARTEFACT_EXPAND_MAX_ITER\n", MAXITER, root > "/dev/stderr"
  }
}

END {
  printf "EXPAND-STATS\tedges=%d\tinherited_rows=%d\tbound_hits=%d\n", nedges, inherited, bound_hits > "/dev/stderr"
}
AWK_EOF
  awk -v GRAPHFILE="$GRAPH_CACHE" -v MAXITER="$MAX_ITER" -f "$TMP/expand.awk" "$TMP/base.tsv" \
      > "$TMP/inherited.tsv" 2> "$TMP/expand.stats"
  cat "$TMP/expand.stats" >&2
  INHERITED_ROWS=$(wc -l < "$TMP/inherited.tsv" | tr -d ' ')
  # A cache that yields no edge is not a measured graph: every table rail
  # would silently stop at the table. "edges=0" is UNMEASURED, never MEASURED.
  NEDGES=$(sed -n 's/^EXPAND-STATS.*edges=\([0-9][0-9]*\).*/\1/p' "$TMP/expand.stats" | tail -1)
  if [ "${NEDGES:-0}" -gt 0 ]; then
    EXPANSION_MEASURED=1
  else
    printf '\n\033[33m● UNMEASURED — the graph cache at %s holds 0 usable edges.\033[0m\n\n' "$GRAPH_CACHE_REL" >&2
  fi
elif [ -n "$EXPAND_CMD" ] || [ -n "$GRAPH_CACHE_REL" ]; then
  # Declared, but nothing to read: a measurement that did not happen.
  printf '\n'
  if [ -n "$GRAPH_CACHE_REL" ]; then CACHE_WHERE=" at $GRAPH_CACHE_REL"; else CACHE_WHERE=" (PF_ARTEFACT_GRAPH_CACHE is not set)"; fi
  printf '\033[33m● UNMEASURED — no artefact-graph cache%s and --refresh-graph not given.\033[0m\n' "$CACHE_WHERE" >&2
  printf '  Writing DIRECT rails only. A rail posed on a TABLE will NOT propagate to the\n' >&2
  printf '  views that read it — transitive (via:) rows are absent, not zero-by-fact.\n' >&2
  printf '  Re-run with --refresh-graph to compute them.\n' >&2
  printf '\n' >&2
else
  EXPANSION_DECLARED=0
fi

# ══ WRITE OUTPUT (atomic) ═══════════════════════════════════════════════════
mkdir -p "$(dirname "$OUTPUT")" || exit 3
sort -t "$(printf '\t')" -k1,1 -k2,2 "$TMP/base.tsv" "$TMP/inherited.tsv" > "$TMP/final.tsv"
mv "$TMP/final.tsv" "$OUTPUT"

DISTINCT_ARTEFACTS=$(cut -f1 "$OUTPUT" | sort -u | wc -l | tr -d ' ')
TOTAL_ROWS=$(wc -l < "$OUTPUT" | tr -d ' ')

printf '\n\033[1mrails-index\033[0m  → %s\n' "$OUTPUT_REL"
printf '  base (direct) rows   : %s\n' "$BASE_ROWS"
printf '  inherited (via:) rows: %s\n' "$INHERITED_ROWS"
printf '  total rows           : %s\n' "$TOTAL_ROWS"
printf '  distinct artefacts   : %s\n' "$DISTINCT_ARTEFACTS"
if [ "$EXPANSION_MEASURED" = 1 ]; then
  printf '  expansion            : MEASURED (graph cache %s)\n' "$GRAPH_CACHE_REL"
  exit 0
elif [ "$EXPANSION_DECLARED" = 0 ]; then
  printf '  expansion            : n/a (no view graph declared: PF_ARTEFACT_EXPAND and PF_ARTEFACT_GRAPH_CACHE are unset)\n'
  exit 0
else
  printf '  expansion            : \033[33mUNMEASURED\033[0m (no usable graph cache — run --refresh-graph)\n'
  exit 1
fi
