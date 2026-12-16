# pi-pilot ratings library: verdict log, Elo replay, acceptance, average cost, suggest.
# Sourced by bin/pi-pilot after lib/pi-pilot-models.sh, and by tests. bash 3.2-compatible.
# Expected from caller: die, usage_die, info, need_val, PI_PILOT_HOME (and resolve_repo,
# load_role, is_zdr_repo for the CLI entry points).

ratings_file() { echo "$PI_PILOT_HOME/ratings/verdicts.jsonl"; }
groups_dir() { echo "$PI_PILOT_HOME/groups/$1/$2"; } # repo group

# Every readable verdict, one JSON object per line. A truncated or foreign line is skipped, so
# one bad line never hides the rest of the log.
_verdict_lines() {
  local vf; vf=$(ratings_file); [ -s "$vf" ] || return 0
  jq -R -c 'fromjson? | select(type == "object")' "$vf"
}

# "B, a=C" -> [["B"],["A","C"]]; rc != 0 on bad syntax or an empty ranking.
_parse_ranking() {
  # jq -R prints nothing and exits 0 on empty input, so reject blank rankings here.
  case "$1" in *[![:space:]]*) ;; *) return 1 ;; esac
  printf '%s\n' "$1" | jq -R -c '
    ascii_upcase | gsub("\\s+"; "") | split(",") | map(split("="))
    | if length == 0 or any(.[]; length == 0 or any(.[]; test("^[A-Z]$") | not))
      then error("bad ranking") else . end' 2>/dev/null
}

_summary_cost() { awk '/^- Cost \(USD\): /{c = substr($0, 15)} END {print (c == "" ? 0 : c + 0)}' "$1" 2>/dev/null || echo 0; }

# Average cost per run per (model, role) over all run summaries. Role "-" when the summary
# predates the "- Role:" line.
ratings_costs() {
  set -- "$PI_PILOT_HOME"/logs/*/*.summary.md
  [ -f "$1" ] || return 0
  awk '
    function flush() { if (m != "") { k = m "\t" (r == "" ? "-" : r); n[k]++; s[k] += c } m = ""; r = ""; c = 0 }
    FNR == 1 { flush() }
    /^- Model: / { m = substr($0, 10); sub(/ \(thinking .*\)$/, "", m) }
    /^- Role: / { r = substr($0, 9) }
    /^- Cost \(USD\): / { c = substr($0, 15) + 0 }
    END { flush(); for (k in n) printf "%s\t%.6f\t%d\n", k, s[k] / n[k], n[k] }' "$@"
}

_RATINGS_ELO_JQ='
def kfac(g): if g < $pg then $kn else $k end;
def live: ([.[] | .supersedes // empty]) as $sup | [.[] | select(.id as $i | ($sup | any(. == $i)) | not)];
live
| reduce (.[] | select(.kind == "compare")) as $v ({};
    ([$v.ranking | to_entries[] | .key as $t | .value[] | {m: ., t: $t}]) as $c
    | ($c | length) as $n
    | . as $st
    | reduce $c[] as $i ($st;
        ($i.m + "\t" + $v.role) as $ki
        | ($st[$ki] // {r: 1500, g: 0}) as $pi
        | (reduce ($c[] | select(.m != $i.m)) as $j (0;
            ($st[$j.m + "\t" + $v.role].r // 1500) as $rj
            | (if $i.t < $j.t then 1 elif $i.t == $j.t then 0.5 else 0 end) as $s
            | (1 / (1 + pow(10; ($rj - $pi.r) / 400))) as $e
            | . + (kfac($pi.g) / ($n - 1)) * ($s - $e))) as $d
        | .[$ki] = {r: ($pi.r + $d), g: ($pi.g + 1)}))
| to_entries[] | "\(.key)\t\(.value.r)\t\(.value.g)"'

# model\trole\telo(1 decimal)\tgames, replayed from the verdict log.
ratings_elo() {
  local vf; vf=$(ratings_file); [ -s "$vf" ] || return 0
  _verdict_lines | jq -r -s --argjson kn "$(policy_elo k-new)" --argjson k "$(policy_elo k)" --argjson pg "$(policy_elo provisional-games)" "$_RATINGS_ELO_JQ" | awk -F'\t' '{printf "%s\t%s\t%.1f\t%s\n", $1, $2, $3, $4}'
}

# model\trole\trate\tn from single verdicts (accepted 1, partial 0.5, rejected 0).
ratings_acceptance() {
  local vf; vf=$(ratings_file); [ -s "$vf" ] || return 0
  _verdict_lines | jq -r -s '([.[] | .supersedes // empty]) as $sup
    | [.[] | select(.kind == "single" and (.id as $i | ($sup | any(. == $i)) | not))]
    | group_by(.model + "\t" + .role)[]
    | "\(.[0].model)\t\(.[0].role)\t\(map({accepted: 1, partial: 0.5, rejected: 0}[.outcome]) | add / length)\t\(length)"'
}

ratings_latest_outcome() { # model role
  local vf; vf=$(ratings_file); [ -s "$vf" ] || return 0
  _verdict_lines | jq -r -s --arg m "$1" --arg r "$2" '([.[] | .supersedes // empty]) as $sup
    | [.[] | select(.kind == "single" and .model == $m and .role == $r and (.id as $i | ($sup | any(. == $i)) | not))]
    | last | .outcome // empty'
}

_verdict_ids() { # repo kind key -> ids in file order
  local vf lines; vf=$(ratings_file); [ -s "$vf" ] || return 0
  lines=$(_verdict_lines) || return 1
  printf '%s\n' "$lines" | jq -r --arg repo "$1" --arg kind "$2" --arg key "$3" \
    'select(.repo == $repo and .kind == $kind and ((.group // .teammate) == $key)) | .id'
}

# Prints "<new id>\t<id to supersede or empty>"; dies on a duplicate without --replace.
_verdict_next_id() { # repo kind key replace
  local ids prev n
  ids=$(_verdict_ids "$1" "$2" "$3") || die "cannot read $(ratings_file); no verdict was recorded"
  prev=$(printf '%s\n' "$ids" | sed '/^$/d' | tail -n 1)
  n=$(printf '%s\n' "$ids" | sed -n 's/^.*#\([0-9][0-9]*\)$/\1/p' | sort -n | tail -n 1)
  if [ -n "$prev" ] && [ "$4" != 1 ]; then die "'$3' already has a verdict ($prev); pass --replace to supersede it"; fi
  printf '%s/%s#%s\t%s\n' "$1" "$3" "$((${n:-0} + 1))" "$prev"
}

_verdict_append() { # json-line
  local vf; vf=$(ratings_file); mkdir -p "$(dirname "$vf")"
  # A crash can leave a last line without its newline; do not glue the new verdict to it.
  if [ -s "$vf" ] && [ -n "$(tail -c 1 "$vf")" ]; then printf '\n' >> "$vf"; fi
  printf '%s\n' "$1" >> "$vf"
}

# Run a command while holding the verdict log lock. noclobber creates the file exclusively; the
# mkdir of uutils coreutils (Ubuntu 26.04) is not atomic, and macOS has no flock.
# The subshell keeps `die` inside the command from skipping the unlock.
_with_verdict_lock() {
  local lock i=0
  lock="$(ratings_file).lock"; mkdir -p "$(dirname "$lock")"
  until ( set -C; : > "$lock" ) 2>/dev/null; do
    i=$((i + 1))
    [ "$i" -lt "${PI_PILOT_VERDICT_LOCK_TRIES:-100}" ] || die "another verdict is being recorded; if none is running, remove $lock"
    sleep 0.1
  done
  # Not the local `lock` in the trap: in bash 3.2 it can be out of scope when `die` exits.
  ( VERDICT_LOCK="$lock"; trap 'rm -f "$VERDICT_LOCK"' EXIT; "$@" )
}

verdict_compare() { _with_verdict_lock _verdict_compare "$@"; }

_verdict_compare() { # repo group ranking replace tags_json note
  local repo="$1" group="$2" ranking="$3" replace="$4" tags="$5" note="$6" gj letters next id sup line
  gj="$(groups_dir "$repo" "$group")/group.json"
  [ -f "$gj" ] || die "unknown compare group '$group' in repo $repo (no $gj)"
  letters=$(_parse_ranking "$ranking") || usage_die "invalid --ranking '$ranking' (letters best first, ties as A=B, e.g. 'B, A=C')"
  jq -e --argjson r "$letters" '([.contestants[].letter] | sort) == ($r | flatten | sort)' "$gj" >/dev/null ||
    die "ranking must name every contestant of '$group' exactly once ($(jq -r '[.contestants[].letter] | join(", ")' "$gj"))"
  next=$(_verdict_next_id "$repo" compare "$group" "$replace") || exit $?
  id=${next%%	*}; sup=${next#*	}
  line=$(jq -c --argjson r "$letters" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg id "$id" --arg sup "$sup" \
    --argjson tags "$tags" --arg note "$note" '
    (.contestants | map({key: .letter, value: .model}) | from_entries) as $m
    | {ts: $ts, id: $id, repo: .repo, kind: "compare", role: .role, group: .group,
       ranking: ($r | map(map($m[.]))),
       costs: (.contestants | map({key: .model, value: .cost}) | from_entries),
       judge_agreed: (if (.judge_opinion.ranking? // null) == null then null
                      else (.judge_opinion.ranking[0] | any(. as $x | $r[0] | any(. == $x))) end),
       tags: $tags, note: $note}
    + (if $sup == "" then {} else {supersedes: $sup} end)' "$gj") || die "cannot build verdict from $gj"
  _verdict_append "$line"
  info "recorded verdict $id"
}

# Run metadata of a teammate, oldest first (logs survive `pi-pilot clean`).
_teammate_metas() { # repo name
  local f
  for f in "$PI_PILOT_HOME/logs/$1/$2"-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].meta; do
    [ -f "$f" ] && echo "$f"
  done
  return 0
}

verdict_single() { _with_verdict_lock _verdict_single "$@"; }

_verdict_single() { # repo name outcome replace tags_json note
  local repo="$1" name="$2" outcome="$3" replace="$4" tags="$5" note="$6" metas first model role cost=0 meta s next id sup line
  case "$outcome" in accepted|partial|rejected) ;; *) usage_die "--outcome must be accepted, partial or rejected" ;; esac
  metas=$(_teammate_metas "$repo" "$name")
  [ -n "$metas" ] || die "unknown teammate '$name' in repo $repo (no runs in $PI_PILOT_HOME/logs/$repo)"
  first=$(printf '%s\n' "$metas" | head -n 1)
  model=$( . "$first"; printf '%s' "${MODEL:-}" )
  role=$( . "$first"; printf '%s' "${ROLE:-}" )
  [ -n "$model" ] && [ -n "$role" ] || die "teammate '$name' has no model or role recorded in $first"
  while IFS= read -r meta; do
    s="${meta%.meta}.summary.md"
    [ -f "$s" ] || continue
    cost=$(awk -v a="$cost" -v b="$(_summary_cost "$s")" 'BEGIN { printf "%.6f", a + b }')
  done <<EOF
$metas
EOF
  next=$(_verdict_next_id "$repo" single "$name" "$replace") || exit $?
  id=${next%%	*}; sup=${next#*	}
  line=$(jq -n -c --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg id "$id" --arg repo "$repo" --arg role "$role" \
    --arg name "$name" --arg model "$model" --arg outcome "$outcome" --argjson cost "$cost" \
    --argjson tags "$tags" --arg note "$note" --arg sup "$sup" '
    {ts: $ts, id: $id, repo: $repo, kind: "single", role: $role, teammate: $name, model: $model,
     outcome: $outcome, cost: ($cost + 0), tags: $tags, note: $note}
    + (if $sup == "" then {} else {supersedes: $sup} end)')
  _verdict_append "$line"
  info "recorded verdict $id"
}

verdict_main() {
  local target ranking="" outcome="" note="" replace=0 repo="" tags='[]'
  [ $# -gt 0 ] && [ -n "$1" ] || usage_die "verdict needs a compare group or a teammate name"
  target="$1"; shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --ranking) need_val "$@"; ranking="$2"; shift 2 ;;
      --outcome) need_val "$@"; outcome="$2"; shift 2 ;;
      --tag) need_val "$@"; tags=$(printf '%s' "$tags" | jq -c --arg t "$2" '. + [$t]'); shift 2 ;;
      --note) need_val "$@"; note="$2"; shift 2 ;;
      --replace) replace=1; shift ;;
      --repo) need_val "$@"; repo="$2"; shift 2 ;;
      *) usage_die "unknown verdict option: $1" ;;
    esac
  done
  if [ -n "$ranking" ] && [ -n "$outcome" ]; then usage_die "use --ranking (compare group) or --outcome (teammate), not both"; fi
  [ -n "$ranking$outcome" ] || usage_die "verdict needs --ranking <letters> or --outcome accepted|partial|rejected"
  if [ -z "$repo" ]; then resolve_repo; repo="$REPO_NAME"; fi
  if [ -n "$ranking" ]; then
    verdict_compare "$repo" "$target" "$ranking" "$replace" "$tags" "$note"
  else
    verdict_single "$repo" "$target" "$outcome" "$replace" "$tags" "$note"
  fi
}

# model\tindex\telo\tgames\tacceptance(-1 = none)\tavg_cost(empty = unknown), candidate order.
_candidate_stats() { # role tier [zdr]
  local role="$1" tier="$2" zdr="${3:-}" row
  {
    tier_candidates "$tier" ${zdr:+"$zdr"} | awk '{ print "K\t" $0 "\t" NR }'
    ratings_elo | awk -F'\t' -v r="$role" '$2 == r { print "E\t" $1 "\t" $3 "\t" $4 }'
    ratings_acceptance | awk -F'\t' -v r="$role" '$2 == r { print "A\t" $1 "\t" $3 }'
    ratings_costs | awk -F'\t' -v r="$role" '$2 == r { print "C\t" $1 "\t" $3 }'
  } | awk -F'\t' '
    $1 == "K" { k[$2] = $3 } $1 == "E" { e[$2] = $3; g[$2] = $4 }
    $1 == "A" { a[$2] = $3 } $1 == "C" { c[$2] = $3 }
    END { for (m in k) printf "%s\t%d\t%.1f\t%d\t%s\t%s\n", m, k[m], (m in e ? e[m] : 1500), g[m] + 0, (m in a ? a[m] : -1), (m in c ? c[m] : "") }' |
    sort -t "$(printf '\t')" -k2,2n | while IFS= read -r row; do
      if provider_is_local "${row%%/*}"; then printf '%s\tyes\n' "$row"; else printf '%s\tno\n' "$row"; fi
    done
}

_RATINGS_SUGGEST_AWK='
function better(i, j) {
  if (c[i] != "" && c[j] == "") return 1
  if (c[i] == "" && c[j] != "") return 0
  if (c[i] != "" && c[i] + 0 != c[j] + 0) return c[i] + 0 < c[j] + 0
  if (a[i] != a[j]) return a[i] > a[j]
  if (e[i] != e[j]) return e[i] > e[j]
  return i < j
}
function stats(i) {
  return sprintf("elo %.1f (%d games), avg cost %s/run, acceptance %s", e[i], g[i], \
    (c[i] == "" ? "unknown" : "$" c[i]), (a[i] < 0 ? "none" : sprintf("%.2f", a[i])))
}
{
  m[NR] = $1; e[NR] = $3 + 0; g[NR] = $4 + 0; a[NR] = $5 + 0; c[NR] = $6; loc[NR] = ($7 == "yes"); n = NR
}
END {
  if (n == 0) { print "none\t-\tno usable model in this tier\t-"; exit }
  subs = 0
  if (pref != "off") {
    L = 0; S = 0
    for (i = 1; i <= n; i++) {
      if (loc[i]) { if (L == 0 || e[i] > e[L]) L = i }
      else if (g[i] >= mg && (S == 0 || e[i] > e[S])) S = i
    }
    if (L > 0) {
      if (pref == "always") why = "local first (always)"
      else {
        split(pref, pp, " "); N = pp[2] + 0
        if (g[L] >= mg && S > 0 && e[S] - e[L] > N) subs = 1
        else why = "local first (margin " N ")"
      }
      if (!subs) { printf "pick\t%s\t%s; %s\t%s\n", m[L], why, stats(L), (S > 0 ? m[S] : "-"); exit }
    }
  }
  q = 0; best = -1e9
  for (i = 1; i <= n; i++) { ok[i] = (g[i] >= mg && !(subs && loc[i])); if (ok[i]) { q++; if (e[i] > best) best = e[i] } }
  if (q >= 2 || subs) {
    w = 0
    for (i = 1; i <= n; i++) if (ok[i] && e[i] >= best - cm) idx[++w] = i
    for (x = 1; x <= w; x++) for (y = x + 1; y <= w; y++) if (better(idx[y], idx[x])) { t = idx[x]; idx[x] = idx[y]; idx[y] = t }
    p = idx[1]
    if (w >= 2) r = m[idx[2]]
    else if (subs) r = m[L]
    else { r = "-"; rb = -1e9; for (i = 1; i <= n; i++) if (ok[i] && i != p && e[i] > rb) { rb = e[i]; r = m[i] } }
    printf "pick\t%s\t%s; best qualified elo %.1f, %d qualified%s\t%s\n", m[p], stats(p), best, q, \
      (subs ? sprintf("; more than %d elo above local %s (%.1f)", N, m[L], e[L]) : ""), r
    exit
  }
  if (n < 2) { printf "none\t-\tonly one usable model in this tier (%s)\t-\n", m[1]; exit }
  f1 = 0; f2 = 0
  for (i = 1; i <= n; i++) {
    if (f1 == 0 || g[i] < g[f1]) { f2 = f1; f1 = i }
    else if (f2 == 0 || g[i] < g[f2]) f2 = i
  }
  printf "explore\t%s,%s\t%d of %d candidates have %d+ games in this role\t-\n", m[f1], m[f2], q, n, mg
}'

# One line: kind\tmodel(s)\treasons\trunner-up\tscope (see Shared interfaces).
ratings_suggest() { # role tier [zdr]
  local role="$1" tier="$2" zdr="${3:-}" res pick up upm pref first mg cm
  mg=$(policy_elo min-games); cm=$(policy_elo cost-margin)
  # Local priority applies only when the failover order itself puts a local provider first.
  pref=$(policy_prefer_local "$tier")
  first=$(failover_order "$tier" ${zdr:+"$zdr"} | head -n 1 | cut -f1)
  if [ -z "$first" ] || ! provider_is_local "$first"; then pref=off; fi
  res=$(_candidate_stats "$role" "$tier" "$zdr" | awk -F'\t' -v pref="$pref" -v mg="$mg" -v cm="$cm" "$_RATINGS_SUGGEST_AWK")
  if [ "${res%%	*}" = pick ]; then
    pick=$(printf '%s' "$res" | cut -f2)
    if [ "$(ratings_latest_outcome "$pick" "$role")" = rejected ]; then
      # A rejection never moves the pick off a preferred local model.
      if [ "$pref" != off ] && provider_is_local "${pick%%/*}"; then
        printf '%s\n' "$res" | awk -F'\t' -v OFS='\t' -v r="$role" '{ $3 = $3 "; last " r " verdict was rejected"; print $0, "same" }'
        return 0
      fi
      if up=$(tier_up "$tier"); then
        upm=$(_candidate_stats "$role" "$up" "$zdr" | awk -F'\t' -v mg="$mg" '$4 >= mg' | sort -t "$(printf '\t')" -k3,3nr | head -n 1 | cut -f1)
        if [ -n "$upm" ]; then
          printf 'pick\t%s\t%s was rejected last time as %s; best qualified %s model\t%s\tup\n' "$upm" "$pick" "$role" "$up" "$pick"
          return 0
        fi
        upm=$(default_model "$up" ${zdr:+"$zdr"} 2>/dev/null | cut -f1)
        if [ -n "$upm" ]; then
          printf 'pick\t%s\t%s was rejected last time as %s; %s tier default (no qualified %s model)\t%s\tup\n' "$upm" "$pick" "$role" "$up" "$up" "$pick"
          return 0
        fi
      fi
      printf '%s\n' "$res" | awk -F'\t' -v OFS='\t' -v r="$role" '{ $3 = $3 "; last " r " verdict was rejected and no higher tier is available"; print $0, "same" }'
      return 0
    fi
  fi
  printf '%s\tsame\n' "$res"
}

ratings_suggest_cli() { # <role> [--repo name]
  local role repo="" root z="" res kind m reasons runner scope
  [ $# -gt 0 ] && [ -n "$1" ] || usage_die "models suggest needs a role"
  role="$1"; shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) need_val "$@"; repo="$2"; shift 2 ;;
      *) usage_die "unknown suggest option: $1" ;;
    esac
  done
  load_role "$role"
  if [ -n "$repo" ]; then
    if is_zdr_repo /nonexistent "$repo"; then z=zdr; fi
  elif root=$(git rev-parse --show-toplevel 2>/dev/null); then
    if is_zdr_repo "$root" "$(basename "$root")"; then z=zdr; fi
  fi
  res=$(ratings_suggest "$role" "$ROLE_TIER" "$z")
  kind=$(printf '%s' "$res" | cut -f1); m=$(printf '%s' "$res" | cut -f2)
  reasons=$(printf '%s' "$res" | cut -f3); runner=$(printf '%s' "$res" | cut -f4); scope=$(printf '%s' "$res" | cut -f5)
  case "$kind" in
    pick)
      echo "pick: $m"
      echo "why: $reasons"
      echo "runner-up: $runner"
      [ "$scope" = up ] && echo "note: this is one tier above $ROLE_TIER; pass --model $m explicitly to use it"
      ;;
    explore)
      echo "not enough data: $reasons"
      echo "try: $PROG compare explore-$role --role $role --task <task.md> --models $m"
      ;;
    *) echo "no suggestion: $reasons" ;;
  esac
  return 0
}

# For spawn without --model: "model\tsuggest: reasons" for a same-tier pick, else nothing.
ratings_spawn_pick() { # role tier [zdr]
  local res m reasons scope
  res=$(ratings_suggest "$1" "$2" "${3:-}") || return 0
  [ "${res%%	*}" = pick ] || return 0
  m=$(printf '%s' "$res" | cut -f2); reasons=$(printf '%s' "$res" | cut -f3); scope=$(printf '%s' "$res" | cut -f5)
  if [ "$scope" = up ]; then
    info "suggest recommends $m ($reasons); it is one tier up, so pass --model $m to use it"
    return 0
  fi
  printf '%s\tsuggest: %s\n' "$m" "$reasons"
}

ratings_table() { # --role <r>
  local role=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --role) need_val "$@"; role="$2"; shift 2 ;;
      *) usage_die "unknown option: $1" ;;
    esac
  done
  [ -n "$role" ] || usage_die "models --role needs a role"
  catalog_ensure
  {
    catalog_rows | awk -F'\t' '$5 == "mechanical" || $5 == "normal" || $5 == "complex" { print "T\t" $1 "/" $2 "\t" $5 }'
    ratings_elo | awk -F'\t' -v r="$role" '$2 == r { print "E\t" $1 "\t" $3 "\t" $4 }'
    ratings_acceptance | awk -F'\t' -v r="$role" '$2 == r { print "A\t" $1 "\t" $3 "\t" $4 }'
    ratings_costs | awk -F'\t' -v r="$role" '$2 == r { print "C\t" $1 "\t" $3 "\t" $4 }'
  } | awk -F'\t' '
    { seen[$2] = 1 }
    $1 == "T" { t[$2] = $3 } $1 == "E" { e[$2] = $3; g[$2] = $4 }
    $1 == "A" { a[$2] = $3; an[$2] = $4 } $1 == "C" { c[$2] = $3; n[$2] = $4 }
    END {
      print "model\ttier\telo\tgames\tacceptance\tavg_cost\truns"
      for (m in seen) printf "%s\t%s\t%s\t%d\t%s\t%s\t%d\n", m, (m in t ? t[m] : "-"), (m in e ? e[m] : "1500.0"), g[m] + 0,
        (m in a ? sprintf("%.2f (%d)", a[m], an[m]) : "- (0)"), (m in c ? sprintf("%.4f", c[m]) : "-"), n[m] + 0
    }' | { IFS= read -r h; echo "$h"; sort -t "$(printf '\t')" -k3,3nr -k1,1; }
}
