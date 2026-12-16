#!/usr/bin/env bash
# Tests for lib/pi-pilot-ratings.sh (verdicts, Elo, acceptance, costs, suggest). No network.
set -u
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export LC_ALL=C
WORK=$(mktemp -d)
trap 'cd /; rm -rf "$WORK"' EXIT
B="$WORK/fakebin"
export PI_PILOT_HOME="$WORK/home"
export PI_CODING_AGENT_DIR="$WORK/piagent"
export PI_PILOT_MODELS_DEV_URL="file://$REPO_DIR/tests/fixtures/models.dev.json"
export PATH="$B:$PATH"
export PROG=pi-pilot
export STATE_DIR="$PI_PILOT_HOME/state"
export NOTICE_INTERVAL=86400
mkdir -p "$B" "$PI_PILOT_HOME" "$PI_CODING_AGENT_DIR" "$STATE_DIR"
cp "$REPO_DIR/tests/fake-pi" "$B/pi"; chmod +x "$B/pi"
cat > "$B/models.txt" <<'EOF'
opencode-go     glm-5.3-flash                1M       128K     yes       no
opencode-go     kimi-k2.7-code               256K     64K      yes       no
opencode-go     kimi-k3                      1M       1M       yes       no
github-copilot  gpt-5.3-codex                128K     32K      yes       no
EOF
echo '{"providers":{}}' > "$PI_CODING_AGENT_DIR/models.json"

die() { echo "$*" >&2; exit 65; }
usage_die() { echo "$*" >&2; exit 64; }
info() { :; }
need_val() { [ $# -ge 2 ] && [ -n "$2" ] || usage_die "missing value for $1"; }
pw_repo_dir() { echo "$REPO_DIR"; }

pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; pass=$((pass + 1)); else echo "FAIL $1: expected '$2', got '$3'"; fail=$((fail + 1)); fi; }
runlib() { ( . "$REPO_DIR/lib/pi-pilot-models.sh"; . "$REPO_DIR/lib/pi-pilot-ratings.sh"; "$@" ); }
fresh() { rm -rf "$PI_PILOT_HOME/ratings" "$PI_PILOT_HOME/logs" "$PI_PILOT_HOME/groups"; mkdir -p "$PI_PILOT_HOME/ratings"; }
VF="$PI_PILOT_HOME/ratings/verdicts.jsonl"

echo "== Elo replay"
fresh; cp "$REPO_DIR/tests/fixtures/verdicts.jsonl" "$VF"
check "elo fixture" "x/a	implementer	1511.8	3|x/a	researcher	1516.0	1|x/b	implementer	1495.7	3|x/b	researcher	1484.0	1|x/c	implementer	1523.4	3|x/d	implementer	1469.1	2" \
  "$(runlib ratings_elo | sort | paste -sd'|' -)"
fresh
i=0; while [ $i -lt 10 ]; do i=$((i + 1)); printf '{"id":"app/k%s#1","repo":"app","kind":"compare","role":"critic","group":"k%s","ranking":[["x/a"],["x/b"]]}\n' $i $i >> "$VF"; done
check "elo K=32 for 10 games" "1610.5" "$(runlib ratings_elo | awk -F'\t' '$1=="x/a"{print $3}')"
printf '{"id":"app/k11#1","repo":"app","kind":"compare","role":"critic","group":"k11","ranking":[["x/a"],["x/b"]]}\n' >> "$VF"
check "elo K=16 after 10 games" "x/a	critic	1614.0	11|x/b	critic	1386.0	11" "$(runlib ratings_elo | sort | paste -sd'|' -)"
fresh
check "elo empty log" "" "$(runlib ratings_elo)"

echo "== acceptance and latest outcome"
fresh; cp "$REPO_DIR/tests/fixtures/verdicts.jsonl" "$VF"
check "acceptance x/a implementer" "x/a	implementer	0.75	2" "$(runlib ratings_acceptance)"
check "latest outcome" accepted "$(runlib ratings_latest_outcome x/a implementer)"
check "latest outcome none" "" "$(runlib ratings_latest_outcome x/b implementer)"

echo "== average cost from summaries"
fresh; mkdir -p "$PI_PILOT_HOME/logs/app"
printf -- '- Model: m/one\n- Role: implementer\n- Cost (USD): 0.1\n' > "$PI_PILOT_HOME/logs/app/s1-20261125-100000.summary.md"
printf -- '- Model: m/one (thinking high)\n- Role: implementer\n- Cost (USD): 0.3\n' > "$PI_PILOT_HOME/logs/app/s2-20261125-100000.summary.md"
printf -- '- Model: m/one\n- Cost (USD): 5\n' > "$PI_PILOT_HOME/logs/app/s3-20261125-100000.summary.md"
check "costs per model and role" "m/one	-	5.000000	1|m/one	implementer	0.200000	2" "$(runlib ratings_costs | sort | paste -sd'|' -)"
check "summary cost" "0.3" "$(runlib _summary_cost "$PI_PILOT_HOME/logs/app/s2-20261125-100000.summary.md")"

echo "== ranking parser"
check "parse ranking" '[["B"],["A","C"]]' "$(runlib _parse_ranking 'b, A=c')"
check "parse ranking bad" 1 "$(runlib _parse_ranking 'A;B' >/dev/null 2>&1 && echo 0 || echo 1)"
check "parse ranking empty" 1 "$(runlib _parse_ranking '' >/dev/null 2>&1 && echo 0 || echo 1)"

echo "== verdict for a compare group"
fresh
mkgroup() { # name judge_ranking_json_or_null
  mkdir -p "$PI_PILOT_HOME/groups/app/$1"
  jq -n --arg g "$1" --argjson j "$2" '{group: $g, repo: "app", role: "implementer", base: "HEAD@abc", task: "t",
    created: "2026-11-25T10:00:00Z",
    contestants: [{letter: "A", name: ($g + "-a"), model: "opencode-go/glm-5.3-flash", exit: 0, cost: 0.01, turns: 1, summary: ""},
                  {letter: "B", name: ($g + "-b"), model: "opencode-go/kimi-k2.7-code", exit: 0, cost: 0.02, turns: 1, summary: ""}],
    judge: null, judge_opinion: (if $j == null then null else {ranking: $j, scores: "", rationale: ""} end)}' \
    > "$PI_PILOT_HOME/groups/app/$1/group.json"
}
mkgroup pf '[["B"],["A"]]'
runlib verdict_compare app pf "b, a" 0 '["tests"]' "first"; check "verdict compare rc" 0 "$?"
check "verdict ranking resolved" '[["opencode-go/kimi-k2.7-code"],["opencode-go/glm-5.3-flash"]]' "$(tail -n1 "$VF" | jq -c .ranking)"
check "verdict id" "app/pf#1" "$(tail -n1 "$VF" | jq -r .id)"
check "verdict costs" '{"opencode-go/glm-5.3-flash":0.01,"opencode-go/kimi-k2.7-code":0.02}' "$(tail -n1 "$VF" | jq -c .costs)"
check "verdict judge agreed" true "$(tail -n1 "$VF" | jq -c .judge_agreed)"
check "verdict tags/note" '["tests"] first' "$(tail -n1 "$VF" | jq -r '"\(.tags | tojson) \(.note)"')"
runlib verdict_compare app pf "A,B" 0 '[]' "" 2>/dev/null; check "second verdict refused" 65 "$?"
runlib verdict_compare app pf "A,B" 1 '[]' ""; check "replace rc" 0 "$?"
check "replace keeps both" 2 "$(wc -l < "$VF" | tr -d ' ')"
check "replace supersedes" "app/pf#2 app/pf#1" "$(tail -n1 "$VF" | jq -r '"\(.id) \(.supersedes)"')"
check "replace judge disagreed" false "$(tail -n1 "$VF" | jq -c .judge_agreed)"
runlib verdict_compare app pf "A" 1 '[]' "" 2>/dev/null; check "ranking missing contestant" 65 "$?"
runlib verdict_compare app pf "A,B,C" 1 '[]' "" 2>/dev/null; check "ranking unknown letter" 65 "$?"
runlib verdict_compare app pf "A=A" 1 '[]' "" 2>/dev/null; check "ranking duplicate letter" 65 "$?"
runlib verdict_compare app pf "A;B" 1 '[]' "" 2>/dev/null; check "ranking syntax" 64 "$?"
runlib verdict_compare app nope "A,B" 0 '[]' "" 2>/dev/null; check "unknown group" 65 "$?"
mkgroup pn null
runlib verdict_compare app pn "A=B" 0 '[]' ""
check "no judge -> judge_agreed null" null "$(tail -n1 "$VF" | jq -c .judge_agreed)"
check "tie ranking" '[["opencode-go/glm-5.3-flash","opencode-go/kimi-k2.7-code"]]' "$(tail -n1 "$VF" | jq -c .ranking)"

echo "== verdict for a single teammate"
fresh; L="$PI_PILOT_HOME/logs/app"; mkdir -p "$L"
printf 'MODEL=opencode-go/glm-5.3-flash\nROLE=critic\n' > "$L/t9-20261125-100000.meta"
printf -- '- Cost (USD): 0.25\n' > "$L/t9-20261125-100000.summary.md"
printf 'MODEL=opencode-go/glm-5.3-flash\nROLE=critic\n' > "$L/t9-20261125-110000.meta"
printf -- '- Cost (USD): 0.5\n' > "$L/t9-20261125-110000.summary.md"
printf 'MODEL=other/model\nROLE=implementer\n' > "$L/t9-x-20261125-100000.meta"
printf -- '- Cost (USD): 9\n' > "$L/t9-x-20261125-100000.summary.md"
runlib verdict_single app t9 accepted 0 '[]' ""; check "single rc" 0 "$?"
check "single line" "single critic opencode-go/glm-5.3-flash accepted 0.75 app/t9#1" \
  "$(tail -n1 "$VF" | jq -r '"\(.kind) \(.role) \(.model) \(.outcome) \(.cost) \(.id)"')"
runlib verdict_single app t9 rejected 0 '[]' "" 2>/dev/null; check "single second refused" 65 "$?"
runlib verdict_single app t9 maybe 1 '[]' "" 2>/dev/null; check "single bad outcome" 64 "$?"
runlib verdict_single app ghost accepted 0 '[]' "" 2>/dev/null; check "single unknown teammate" 65 "$?"

echo "== verdict_main parsing"
fresh; mkgroup pm '[["A"],["B"]]'
runlib verdict_main pm --ranking "A, B" --repo app --tag x --tag y --note hi; check "main rc" 0 "$?"
check "main tags note" '["x","y"] hi' "$(tail -n1 "$VF" | jq -r '"\(.tags | tojson) \(.note)"')"
runlib verdict_main pm --ranking A,B --outcome accepted --repo app 2>/dev/null; check "main both modes" 64 "$?"
runlib verdict_main pm --repo app 2>/dev/null; check "main no mode" 64 "$?"
runlib verdict_main 2>/dev/null; check "main no target" 64 "$?"

echo "== damaged log and concurrent verdicts"
fresh; mkgroup dmg null
printf '{"id":"app/z#1","repo":"app","kind":"compare","role":"critic","group":"z","ranking":[["x/a"],["x/b"]]}\n{"id":"app/z#2","repo":"app","kind":"comp' > "$VF"
check "damaged line keeps elo" "x/a	critic	1516.0	1|x/b	critic	1484.0	1" "$(runlib ratings_elo 2>/dev/null | sort | paste -sd'|' -)"
runlib verdict_compare app dmg "A, B" 0 '[]' "" 2>/dev/null; rc=$?
check "append after damaged line rc" 0 "$rc"
check "append after damaged line is readable" "app/dmg#1" "$(tail -n 1 "$VF" | jq -r .id)"
check "damaged line is kept" 3 "$(wc -l < "$VF" | tr -d ' ')"
fresh; mkdir -p "$PI_PILOT_HOME/logs/app"
printf 'MODEL=x/a\nROLE=critic\n' > "$PI_PILOT_HOME/logs/app/par-20261125-100000.meta"
: > "$WORK/verdict.err"
i=0; while [ $i -lt 8 ]; do i=$((i + 1)); runlib verdict_single app par accepted 1 '[]' "" 2>>"$WORK/verdict.err" & done; wait
check "concurrent verdicts all written" 8 "$(wc -l < "$VF" | tr -d ' ')"
check "concurrent verdicts unique ids" 8 "$(jq -r .id "$VF" | sort -u | wc -l | tr -d ' ')"
[ "$(jq -r .id "$VF" | sort -u | wc -l | tr -d ' ')" = 8 ] || { jq -c '[.ts, .id, .supersedes]' "$VF"; cat "$WORK/verdict.err"; }
check "concurrent verdicts one live" "x/a	critic	1	1" "$(runlib ratings_acceptance)"
check "lock released" no "$([ -e "$VF.lock" ] && echo yes || echo no)"
runlib verdict_single app par accepted 0 '[]' "" 2>/dev/null; check "duplicate still refused" 65 "$?"
check "lock released after refusal" no "$([ -e "$VF.lock" ] && echo yes || echo no)"
mkdir "$VF.lock"
PI_PILOT_VERDICT_LOCK_TRIES=2 runlib verdict_single app par accepted 1 '[]' "" 2>/dev/null; check "held lock refused" 65 "$?"
rmdir "$VF.lock"
fresh; mkgroup par2 null
: > "$WORK/verdict.err"
i=0; while [ $i -lt 8 ]; do i=$((i + 1)); runlib verdict_compare app par2 "A, B" 1 '[]' "" 2>>"$WORK/verdict.err" & done; wait
check "concurrent compare verdicts all written" 8 "$(wc -l < "$VF" | tr -d ' ')"
check "concurrent compare verdicts unique ids" 8 "$(jq -r .id "$VF" | sort -u | wc -l | tr -d ' ')"
[ "$(jq -r .id "$VF" | sort -u | wc -l | tr -d ' ')" = 8 ] || { jq -c '[.ts, .id, .supersedes]' "$VF"; cat "$WORK/verdict.err"; }
mkgroup par3 null; mkdir "$VF.lock"
PI_PILOT_VERDICT_LOCK_TRIES=2 runlib verdict_compare app par3 "A, B" 0 '[]' "" 2>/dev/null; check "held lock refuses compare" 65 "$?"
rmdir "$VF.lock"
fresh; mkgroup rf null
mkdir -p "$WORK/badjq"
runlib verdict_compare app rf "A, B" 0 '[]' "" 2>/dev/null
printf '#!/bin/sh\ncase "$*" in *fromjson*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v jq)" > "$WORK/badjq/jq"; chmod +x "$WORK/badjq/jq"
out=$(PATH="$WORK/badjq:$PATH" runlib verdict_compare app rf "A, B" 1 '[]' "" 2>&1); check "failed log read refuses the verdict" 65 "$?"
check "failed log read says so" yes "$(printf '%s\n' "$out" | grep 'cannot read' >/dev/null && echo yes || echo no)"
check "failed log read writes nothing" 1 "$(wc -l < "$VF" | tr -d ' ')"
check "failed log read releases the lock" no "$([ -e "$VF.lock" ] && echo yes || echo no)"

echo "== suggest"
fresh; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
cat > "$PI_PILOT_HOME/models.conf" <<'EOF'
tier      opencode-go/glm-5.3-flash      normal
tier      opencode-go/kimi-k2.7-code     normal
tier      opencode-go/kimi-k3            normal
tier      github-copilot/gpt-5.3-codex   complex
block     */muse-spark-*
failover  normal   auto
failover  complex  auto
EOF
G=opencode-go/glm-5.3-flash; K27=opencode-go/kimi-k2.7-code; K3=opencode-go/kimi-k3
check "suggest no data explores" "explore	$G,$K27	0 of 3 candidates have 5+ games in this role	-	same" \
  "$(runlib ratings_suggest implementer normal)"
check "spawn pick no data" "" "$(runlib ratings_spawn_pick implementer normal)"
i=0; while [ $i -lt 3 ]; do i=$((i + 1))
  printf '{"id":"app/s%sa#1","repo":"app","kind":"compare","role":"implementer","group":"s%sa","ranking":[["%s"],["%s"],["%s"]]}\n' $i $i "$K3" "$K27" "$G" >> "$VF"
  printf '{"id":"app/s%sb#1","repo":"app","kind":"compare","role":"implementer","group":"s%sb","ranking":[["%s"],["%s"],["%s"]]}\n' $i $i "$K27" "$K3" "$G" >> "$VF"
done
mkdir -p "$PI_PILOT_HOME/logs/app"
printf -- '- Model: %s\n- Role: implementer\n- Cost (USD): 0.30\n' "$K27" > "$PI_PILOT_HOME/logs/app/c1-20261125-100000.summary.md"
printf -- '- Model: %s\n- Role: implementer\n- Cost (USD): 0.10\n' "$K3" > "$PI_PILOT_HOME/logs/app/c2-20261125-100000.summary.md"
printf -- '- Model: %s\n- Role: implementer\n- Cost (USD): 0.01\n' "$G" > "$PI_PILOT_HOME/logs/app/c3-20261125-100000.summary.md"
# Elo now: kimi-k2.7-code 1542.0, kimi-k3 1539.1, glm 1418.9 (6 games each).
out=$(runlib ratings_suggest implementer normal)
check "suggest pick cheapest within 50" "pick $K3 $K27 same" "$(printf '%s' "$out" | awk -F'\t' '{print $1, $2, $4, $5}')"
check "suggest reasons" yes "$(printf '%s' "$out" | grep -q 'elo 1539.1 (6 games)' && printf '%s' "$out" | grep -q 'best qualified elo 1542.0' && echo yes || echo no)"
check "spawn pick qualified" "$K3" "$(runlib ratings_spawn_pick implementer normal | cut -f1)"
check "spawn pick reason prefix" "suggest:" "$(runlib ratings_spawn_pick implementer normal | cut -f2 | cut -d' ' -f1)"
printf '{"id":"app/r1#1","repo":"app","kind":"single","role":"implementer","teammate":"r1","model":"%s","outcome":"rejected","cost":0.1}\n' "$K3" >> "$VF"
out=$(runlib ratings_suggest implementer normal)
check "rejected pick escalates to tier default" "pick github-copilot/gpt-5.3-codex $K3 up" "$(printf '%s' "$out" | awk -F'\t' '{print $1, $2, $4, $5}')"
check "spawn pick never escalates" "" "$(runlib ratings_spawn_pick implementer normal)"
sed -i.bak '$d' "$VF" && rm -f "$VF.bak"
out=$(PI_PILOT_ZDR_MODELS="opencode-go/kimi-k3" runlib ratings_suggest implementer normal zdr)
check "zdr leaves one candidate -> none" none "$(printf '%s' "$out" | cut -f1)"
check "zdr excludes non-zdr models" no "$(printf '%s' "$out" | grep -q glm && echo yes || echo no)"

echo "== ratings table"
out=$(runlib ratings_table --role implementer)
check "table header" "model	tier	elo	games	acceptance	avg_cost	runs" "$(printf '%s\n' "$out" | head -n 1)"
check "table first row best elo" "$K27	normal	1542.0	6	- (0)	0.3000	1" "$(printf '%s\n' "$out" | sed -n 2p)"
check "table includes unrated tier rows" yes "$(printf '%s\n' "$out" | grep -q '^github-copilot/gpt-5.3-codex	complex	1500.0	0' && echo yes || echo no)"
runlib ratings_table 2>/dev/null; check "table needs role" 64 "$?"
rm -f "$PI_PILOT_HOME/models.conf"; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
echo "== suggest with local priority"
fresh; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
echo 'loc             lm1                          128K     32K      yes       no' >> "$B/models.txt"
cat > "$PI_PILOT_HOME/models.conf" <<'EOF'
tier	opencode-go/kimi-k3	normal
tier	opencode-go/kimi-k2.7-code	normal
tier	loc/lm1	normal
local	loc	on
block	*/muse-spark-*
EOF
LM=loc/lm1
pickof() { runlib ratings_suggest implementer "${1:-normal}" | cut -f1,2 | tr '\t' ' '; }
check "local: no data picks local" "pick $LM" "$(pickof)"
check "local: serves mechanical" "pick $LM" "$(pickof mechanical)"
check "local: spawn pick" "$LM" "$(runlib ratings_spawn_pick implementer normal | cut -f1)"
i=0; while [ $i -lt 5 ]; do i=$((i + 1))
  printf '{"id":"app/l%s#1","repo":"app","kind":"compare","role":"implementer","group":"l%s","ranking":[["%s"],["%s"]]}\n' $i $i "$K3" "$LM" >> "$VF"
done
# kimi-k3 is now about 134 Elo above the local model, 5 games each.
check "local: inside margin 200 stays local" "pick $LM" "$(pickof)"
check "local: runner-up is the subscription" "$K3" "$(runlib ratings_suggest implementer normal | cut -f4)"
runlib models_main set prefer-local margin 100 >/dev/null
check "local: beyond margin picks subscription" "pick $K3" "$(pickof)"
check "local: beyond margin says why" yes "$(runlib ratings_suggest implementer normal | grep -q 'more than 100 elo above local loc/lm1' && echo yes || echo no)"
runlib models_main set elo min-games 6 >/dev/null
check "local: min-games not reached stays local" "pick $LM" "$(pickof)"
runlib models_main set elo min-games 5 >/dev/null
runlib models_main set prefer-local always >/dev/null
check "local: always" "pick $LM" "$(pickof)"
printf '{"id":"app/lr#1","repo":"app","kind":"single","role":"implementer","teammate":"lr","model":"%s","outcome":"rejected","cost":0}\n' "$LM" >> "$VF"
check "local: rejection keeps local" "pick $LM" "$(pickof)"
check "local: rejection in reasons" yes "$(runlib ratings_suggest implementer normal | cut -f3 | grep -q 'verdict was rejected' && echo yes || echo no)"
runlib models_main set prefer-local off >/dev/null
check "local: off uses elo and cost" "pick $K3" "$(pickof)"
runlib models_main set prefer-local always >/dev/null
runlib models_main set failover normal opencode-go local >/dev/null
check "local: user order with subscription first" "pick $K3" "$(pickof)"

echo "== configurable elo"
fresh; rm -f "$PI_PILOT_HOME/models.conf"; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
printf '{"id":"app/e1#1","repo":"app","kind":"compare","role":"critic","group":"e1","ranking":[["x/a"],["x/b"]]}\n' > "$VF"
check "elo default k-new" "1516.0" "$(runlib ratings_elo | awk -F'\t' '$1=="x/a"{print $3}')"
runlib models_main set elo k-new 64 >/dev/null
check "elo k-new 64" "1532.0" "$(runlib ratings_elo | awk -F'\t' '$1=="x/a"{print $3}')"
runlib models_main set elo provisional-games 0 >/dev/null
check "elo provisional-games 0 uses k" "1508.0" "$(runlib ratings_elo | awk -F'\t' '$1=="x/a"{print $3}')"
rm -f "$PI_PILOT_HOME/models.conf"; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
