# pi-pilot compare: run one task on 2-4 models in parallel, write a blind bundle, optional judge.
# Sourced by bin/pi-pilot after the models and ratings libraries. bash 3.2-compatible.
# Expected from caller: die, usage_die, info, need_val, valid_name, lower, resolve_repo, load_role,
# self_path, require_cmd, PROG, PI_PILOT_HOME.

# Leading letters of the model id after the provider: kimi-k2.7-code -> kimi.
model_family() { printf '%s' "${1#*/}" | sed -E 's/^([A-Za-z]+).*/\1/' | tr 'A-Z' 'a-z'; }

_final_response() { # summary.md
  awk '/^## Final worker response$/ { f = 1; next }
       f && /^## (Working tree changes|Commits on|Contract violation|Pi stderr)/ { exit }
       f { print }' "$1"
}

_contestant_diff() { # worktree stat|full base ; tracked changes plus untracked files
  local wt="$1" f
  if [ "$2" = stat ]; then git -C "$wt" diff --stat "$3"; else git -C "$wt" diff "$3"; fi
  git -C "$wt" -c core.quotePath=false ls-files --others --exclude-standard | while IFS= read -r f; do
    if [ "$2" = stat ]; then git -C "$wt" diff --no-index --stat -- /dev/null "$f"; else git -C "$wt" diff --no-index -- /dev/null "$f"; fi
  done
  return 0
}

# Replace every contestant model id (with and without provider) by [model]. Longest ids first,
# so one id that is a prefix of another leaves no remainder. \001 marks a replacement, so the
# text "[model]" is never matched again.
_redact() { # file model...
  local f="$1"; shift
  awk -v list="$*" '
    BEGIN {
      n = split(list, ids, " ")
      for (i = 1; i <= n; i++) { ids[n + i] = ids[i]; sub(/^[^\/]*\//, "", ids[n + i]) }
      n *= 2
      for (i = 2; i <= n; i++) for (j = i; j > 1 && length(ids[j]) > length(ids[j - 1]); j--) { t = ids[j]; ids[j] = ids[j - 1]; ids[j - 1] = t }
      for (i = 1; i <= n; i++) ids[i] = tolower(ids[i])
    }
    {
      for (i = 1; i <= n; i++) while ((p = index(tolower($0), ids[i])) > 0) $0 = substr($0, 1, p - 1) "\001" substr($0, p + length(ids[i]))
      gsub(/\001/, "[model]")
      print
    }' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}

# Parse the judge's fenced verdict block into judge_opinion JSON (never fails).
_parse_judge() { # response_file "A B"
  local block ranking scores rationale r
  block=$(tr -d '\r' < "$1" | sed 's/^[[:space:]]*//' | awk '/^```verdict[[:space:]]*$/ { f = 1; next } f && /^```/ { exit } f { print }')
  if [ -z "$block" ]; then jq -n -c '{error: "no fenced verdict block in the judge response"}'; return 0; fi
  ranking=$(printf '%s\n' "$block" | sed -n 's/^ranking:[[:space:]]*//p' | head -n 1)
  scores=$(printf '%s\n' "$block" | sed -n 's/^scores:[[:space:]]*//p' | head -n 1)
  rationale=$(printf '%s\n' "$block" | sed -n 's/^rationale:[[:space:]]*//p' | head -n 1)
  if ! r=$(_parse_ranking "$ranking"); then jq -n -c --arg x "$ranking" '{error: ("invalid ranking line: " + $x)}'; return 0; fi
  if ! jq -e -n --argjson r "$r" --arg l "$2" '($r | flatten | sort) == ($l | split(" ") | sort)' >/dev/null; then
    jq -n -c --arg x "$ranking" '{error: ("ranking does not name every contestant exactly once: " + $x)}'; return 0
  fi
  jq -n -c --argjson r "$r" --arg s "$scores" --arg ra "$rationale" '{ranking: $r, scores: $s, rationale: $ra}'
}

# Run a command in the background and wait for it, so a signal reaches our trap at once.
CMP_PID=""
_run_waiting() { # output_file command...
  local out="$1"; shift
  "$@" >> "$out" 2>&1 < /dev/null &
  CMP_PID=$!
  wait "$CMP_PID"
}

# Ctrl-C or TERM: stop every model this compare started. Background spawns ignore INT, and a
# Pi process has its own process group, so nothing else would stop them.
_stop_compare() { # code names groupdir
  local name pid list=""
  trap '' INT TERM HUP
  for pid in $CMP_PID $(cut -d' ' -f2 "$3/.pids" 2>/dev/null); do kill -TERM "$pid" 2>/dev/null; done
  for name in $2; do
    ( set_paths "$REPO_NAME" "$name"; stop_worker )
    [ -e "$PI_PILOT_HOME/worktrees/$REPO_NAME/$name" ] && list="$list $PROG clean $name --force;"
  done
  rm -f "$3/.pids" "$3/.codes"
  if [ -f "$3/group.json" ]; then
    info "compare interrupted while judging; the contestants had finished. Review them, then: $PROG verdict $(basename "$3") --ranking <letters best first>"
  else
    info "compare interrupted; its models were stopped. To run it again, discard their work first:$list"
  fi
  exit "$1"
}

# Wait until a background spawn has created its teammate (worktree done) or exited.
_wait_started() { # name pid
  local i=0 tj="$PI_PILOT_HOME/teams/$REPO_NAME/$1/teammate.json"
  while [ $i -lt 300 ]; do
    [ -f "$tj" ] && return 0
    kill -0 "$2" 2>/dev/null || return 0
    sleep 0.1; i=$((i + 1))
  done
  return 0
}

_latest_summary() { # name -> summary path or empty
  local lat
  lat=$(cat "$PI_PILOT_HOME/logs/$REPO_NAME/$1.latest" 2>/dev/null) || return 0
  [ -f "$PI_PILOT_HOME/logs/$REPO_NAME/$1-$lat.summary.md" ] && echo "$PI_PILOT_HOME/logs/$REPO_NAME/$1-$lat.summary.md"
  return 0
}

cmd_compare() {
  local group role="" task="" message="" models="" judge="" base=HEAD tm=""
  [ $# -gt 0 ] && [ -n "$1" ] || usage_die "compare needs a group name"
  case "$1" in -h|--help) usage; return 0 ;; esac
  group="$1"; shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --role) need_val "$@"; role="$2"; shift 2 ;;
      --task) need_val "$@"; task="$2"; shift 2 ;;
      --message) need_val "$@"; message="$2"; shift 2 ;;
      --models) need_val "$@"; models="$2"; shift 2 ;;
      --judge) need_val "$@"; judge="$2"; shift 2 ;;
      --base) need_val "$@"; base="$2"; shift 2 ;;
      --tmux) tm=--tmux; shift ;;
      *) usage_die "unknown compare option: $1" ;;
    esac
  done
  require_cmd git; require_cmd jq
  valid_name "$group" || die "invalid group name '$group' (letters, digits, . _ -)"
  [ -n "$role" ] || usage_die "compare needs --role"
  if [ -n "$task" ] && [ -n "$message" ]; then usage_die "use --task or --message, not both"; fi
  [ -n "$task$message" ] || usage_die "compare needs --task or --message"
  [ -z "$task" ] || [ -f "$task" ] || die "task file not found: $task"
  local list n
  list=$(printf '%s' "$models" | tr ',' '\n' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^$/d')
  n=$(printf '%s\n' "$list" | sed '/^$/d' | wc -l | tr -d ' ')
  { [ "$n" -ge 2 ] && [ "$n" -le 4 ]; } || usage_die "--models needs 2 to 4 comma-separated models"
  [ "$(printf '%s\n' "$list" | sort -u | wc -l | tr -d ' ')" = "$n" ] || usage_die "--models lists the same model twice"
  load_role "$role"
  resolve_repo
  cd "$REPO_ROOT" || die "cannot cd to $REPO_ROOT"

  local tsv="" i=0 m L name
  for m in $list $judge; do
    case "$(lower "$m")" in *muse-spark*) die "Muse Spark models are not allowed for workers" ;; esac
  done
  for m in $list; do
    i=$((i + 1)); L=$(printf 'ABCD' | cut -c "$i"); name="$group-$(lower "$L")"
    valid_name "$name" || die "invalid teammate name '$name'"
    [ ! -e "$PI_PILOT_HOME/worktrees/$REPO_NAME/$name" ] || die "teammate '$name' already exists; clean it or pick another group name"
    tsv="$tsv$L	$name	$m
"
  done
  if [ -n "$judge" ] && [ -e "$PI_PILOT_HOME/worktrees/$REPO_NAME/$group-judge" ]; then
    die "teammate '$group-judge' already exists; clean it or pick another group name"
  fi
  local gdir base_sha self
  gdir=$(groups_dir "$REPO_NAME" "$group")
  [ ! -e "$gdir/group.json" ] || die "compare group '$group' already exists ($gdir)"
  base_sha=$(git rev-parse --verify --end-of-options "$base^{commit}" 2>/dev/null) || die "unknown --base '$base'"
  self=$(self_path) || die "cannot resolve the pi-pilot executable"
  mkdir -p "$gdir"
  rm -f "$gdir"/*.out   # left by an interrupted run
  if [ -n "$message" ]; then printf '%s\n' "$message" > "$gdir/task.md"; else cp "$task" "$gdir/task.md"; fi
  : > "$gdir/.pids"; : > "$gdir/.codes"
  local names
  names=$(printf '%s' "$tsv" | cut -f2 | tr '\n' ' ')
  [ -z "$judge" ] || names="$names $group-judge"
  # shellcheck disable=SC2064
  trap "_stop_compare 130 '$names' '$gdir'" INT
  # shellcheck disable=SC2064
  trap "_stop_compare 143 '$names' '$gdir'" TERM
  # shellcheck disable=SC2064
  trap "_stop_compare 129 '$names' '$gdir'" HUP

  # Subscriptions run in parallel. Local contestants run one after another: a local router
  # may hold one model at a time.
  local pid code
  while IFS='	' read -r L name m; do
    [ -n "$L" ] || continue
    if provider_is_local "${m%%/*}"; then continue; fi
    "$self" spawn "$name" --role "$role" --task "$gdir/task.md" --model "$m" --base "$base_sha" ${tm:+"$tm"} \
      > "$gdir/$L.out" 2>&1 < /dev/null &
    pid=$!
    echo "$L $pid" >> "$gdir/.pids"
    _wait_started "$name" "$pid"
  done <<EOF
$tsv
EOF
  info "compare $group: ${n} contestants (logs: $gdir/<letter>.out)"
  while IFS='	' read -r L name m; do
    [ -n "$L" ] || continue
    provider_is_local "${m%%/*}" || continue
    _run_waiting "$gdir/$L.out" "$self" spawn "$name" --role "$role" --task "$gdir/task.md" --model "$m" --base "$base_sha" ${tm:+"$tm"}; code=$?
    if [ -n "$tm" ] && [ "$code" -eq 0 ]; then
      _run_waiting "$gdir/$L.out" "$self" wait "$name"; code=$?
    fi
    echo "$L $code" >> "$gdir/.codes"
  done <<EOF
$tsv
EOF
  while read -r L pid; do
    wait "$pid"; code=$?
    if [ -n "$tm" ] && [ "$code" -eq 0 ]; then
      _run_waiting "$gdir/$L.out" "$self" wait "$group-$(lower "$L")"; code=$?
    fi
    echo "$L $code" >> "$gdir/.codes"
  done < "$gdir/.pids"

  # Exit code rule: 0 if any contestant succeeded, else the first bad code in --models order.
  local any_ok=0 first_bad=""
  while IFS='	' read -r L name m; do
    [ -n "$L" ] || continue
    code=$(awk -v l="$L" '$1 == l { print $2 }' "$gdir/.codes")
    if [ "$code" -eq 0 ]; then any_ok=1; elif [ -z "$first_bad" ]; then first_bad=$code; fi
  done <<EOF
$tsv
EOF

  local cj='[]' sum cost turns
  while IFS='	' read -r L name m; do
    [ -n "$L" ] || continue
    code=$(awk -v l="$L" '$1 == l { print $2 }' "$gdir/.codes")
    sum=$(_latest_summary "$name"); cost=0; turns=0
    if [ -n "$sum" ]; then
      cost=$(_summary_cost "$sum")
      turns=$(awk '/^- Turns: / { print substr($0, 10) + 0; exit }' "$sum")
    fi
    cj=$(printf '%s' "$cj" | jq -c --arg L "$L" --arg n "$name" --arg m "$m" --argjson e "${code:-1}" \
      --argjson c "${cost:-0}" --argjson t "${turns:-0}" --arg s "$sum" \
      '. + [{letter: $L, name: $n, model: $m, exit: $e, cost: $c, turns: $t, summary: $s}]')
  done <<EOF
$tsv
EOF

  {
    echo "# Compare bundle: $group"
    echo
    echo "Role: $role. Every contestant ran the same task from the same base commit. Contestants are labelled by letter only."
    while IFS='	' read -r L name m; do
      [ -n "$L" ] || continue
      code=$(awk -v l="$L" '$1 == l { print $2 }' "$gdir/.codes")
      sum=$(_latest_summary "$name")
      echo; echo "## Contestant $L"; echo; echo "- Exit code: $code"; echo
      echo "### Final response"; echo
      if [ -n "$sum" ]; then _final_response "$sum"; else echo "_no run summary (the spawn failed before Pi started)_"; fi
      local wt="$PI_PILOT_HOME/worktrees/$REPO_NAME/$name"
      echo; echo "### Diff stat"; echo; echo '```text'; [ -d "$wt" ] && _contestant_diff "$wt" stat "$base_sha"; echo '```'
      if [ "$ROLE_ACCESS" = write ]; then
        echo; echo "### Diff"; echo; echo '```diff'; [ -d "$wt" ] && _contestant_diff "$wt" full "$base_sha"; echo '```'
      fi
    done <<EOF
$tsv
EOF
  } > "$gdir/bundle.md"
  _redact "$gdir/bundle.md" $list

  jq -n --arg g "$group" --arg repo "$REPO_NAME" --arg role "$role" --arg base "$base@$base_sha" \
    --arg task "$gdir/task.md" --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson c "$cj" \
    '{group: $g, repo: $repo, role: $role, base: $base, task: $task, created: $created,
      contestants: $c, judge: null, judge_opinion: null}' > "$gdir/group.json"

  if [ -n "$judge" ]; then
    local jn="$group-judge" jcode jsum op fam letters
    fam=$(model_family "$judge")
    while IFS='	' read -r L name m; do
      [ -n "$L" ] || continue
      [ "$(model_family "$m")" = "$fam" ] && info "warning: judge $judge is in the same model family ($fam) as contestant $L; its opinion may be biased"
    done <<EOF
$tsv
EOF
    {
      echo "# Judge: $group"
      echo
      echo "Rank the contestants' results for the task below. The repository in your working directory is the"
      echo "base commit every contestant started from; their changes exist only in the diffs in this file."
      echo "Read the base code where needed. Follow your role instructions and end with exactly one fenced verdict block."
      echo
      echo "## Task"
      echo
      cat "$gdir/task.md"
      echo
      cat "$gdir/bundle.md"
    } > "$gdir/judge-task.md"
    info "compare $group: judge $jn running"
    _run_waiting "$gdir/judge.out" "$self" spawn "$jn" --role judge --task "$gdir/judge-task.md" --model "$judge" --base "$base_sha"; jcode=$?
    jsum=$(_latest_summary "$jn")
    letters=$(printf '%s' "$tsv" | cut -f1 | sed '/^$/d' | tr '\n' ' ' | sed 's/ $//')
    if [ -n "$jsum" ]; then
      _final_response "$jsum" > "$gdir/judge-response.md"
      op=$(_parse_judge "$gdir/judge-response.md" "$letters")
    else
      op='{"error":"the judge run produced no summary (see judge.out)"}'
    fi
    jq --arg n "$jn" --arg m "$judge" --argjson e "$jcode" --argjson op "$op" \
      '.judge = {name: $n, model: $m, exit: $e} | .judge_opinion = $op' "$gdir/group.json" > "$gdir/group.json.tmp" &&
      mv "$gdir/group.json.tmp" "$gdir/group.json"
  fi

  echo "compare $group ($role, base ${base_sha:0:12}):"
  jq -r '.contestants[] | "  \(.letter)  \(.model)  exit \(.exit)  $\(.cost)  \(.name)"' "$gdir/group.json"
  echo "bundle: $gdir/bundle.md"
  jq -r 'if .judge_opinion == null then empty
         elif .judge_opinion.error then "judge: \(.judge_opinion.error)"
         else "judge (\(.judge.model)): \(.judge_opinion.ranking | map(join("=")) | join(", ")) - \(.judge_opinion.rationale)" end' "$gdir/group.json"
  echo "next: review each worktree, integrate the winner, then: $PROG verdict $group --ranking <letters best first>"
  rm -f "$gdir/.pids" "$gdir/.codes"
  trap - INT TERM HUP
  [ "$any_ok" = 1 ] && return 0
  return "${first_bad:-1}"
}
