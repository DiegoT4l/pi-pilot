#!/bin/bash
# Regression tests for bin/pi-pilot using a fake `pi` (no model calls, no cost).
# Everything runs in a throwaway directory with its own PI_PILOT_HOME; the real
# ~/.pi-pilot and Pi state are never touched. tmux runs on a private server (own socket
# dir) and git ignores the global/system config. tmux tests are skipped when tmux is missing.
#
# Usage: tests/run.sh

set -u

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd -P)
PW="$REPO_DIR/bin/pi-pilot"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/pi-pilot-tests.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
B="$WORK/fakebin"
TMUX_DIR=$(mktemp -d /tmp/pwt.XXXXXX)  # short path: unix socket paths are length-limited
unset TMUX
export TMUX_TMPDIR="$TMUX_DIR"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# Only ever targets the private socket, never the user's tmux server.
trap 'tmux -S "$TMUX_DIR/tmux-$(id -u)/default" kill-server 2>/dev/null; cd /; rm -rf "$WORK" "$TMUX_DIR"' EXIT

mkdir -p "$B" "$WORK/repos"
cp "$REPO_DIR/tests/fake-pi" "$B/pi"
chmod +x "$B/pi"
# Use the fixture models.dev.json and a small model list for all launcher tests;
# the models integration section below replaces models.txt with the full fixture.
export PI_PILOT_MODELS_DEV_URL="file://$REPO_DIR/tests/fixtures/models.dev.json"
cat > "$B/models.txt" <<'EOF'
opencode-go     glm-5.3-flash                1M       128K     yes       no
opencode-go     kimi-k2.7-code               256K     64K      yes       no
opencode-go     kimi-k3                      1M       1M       yes       no
EOF

# The suite may itself run inside a worker; do not inherit that worker's settings.
for v in $(env | sed -n 's/^\(PI_PILOT_[A-Z_]*\)=.*/\1/p'); do
  case "$v" in PI_PILOT_MODELS_DEV_URL) ;; *) unset "$v" ;; esac
done
export PI_PILOT_HOME="$WORK/home"
export PI_PILOT_ZDR_REPOS="acme-api acme-vault"
export PI_CODING_AGENT_DIR="$WORK/piagent"
export PI_PILOT_CONTRACT="$REPO_DIR/skill/pi-pilot/worker-contract.md"
export PATH="$B:$PATH"

pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; pass=$((pass + 1)); else echo "FAIL $1: expected '$2', got '$3'"; fail=$((fail + 1)); fi; }
truthy() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }
mode() { echo "$1" > "$B/mode"; }
# Waits up to 10s for FILE to have a non-empty line N.
wait_line() { local i=0; while [ $i -lt 100 ]; do [ -n "$(sed -n "${2}p" "$1" 2>/dev/null)" ] && return 0; sleep 0.1; i=$((i + 1)); done; return 1; }
timeout_run() { local s="$1"; shift; perl -e 'alarm shift; exec @ARGV' "$s" "$@"; }
gitc() { git -c user.name=t -c user.email=t@t "$@"; }
mkrepo() { mkdir -p "$1" && (cd "$1" && git init -q -b main && echo x > README.md && git add . && gitc commit -qm init); }
logs() { echo "$PI_PILOT_HOME/logs/app"; }

printf '# Task\nDo it\n' > "$WORK/task.md"
T="--task $WORK/task.md --model opencode-go/glm-5.3-flash"
mkrepo "$WORK/repos/app"
cd "$WORK/repos/app" || exit 1

echo "== exit code propagation and failure detection (foreground)"
for m in success:0 error0:3 exit7:7 garbage:0 nullcmd:0 length:3 tooluse:3 nosettle:3; do
  mode "${m%%:*}"; w="w-${m%%:*}"
  "$PW" spawn "$w" $T >/dev/null 2>&1
  check "fg ${m%%:*}" "${m#*:}" "$?"
  check "fg ${m%%:*} writes .exit" yes "$(truthy test -f "$(logs)/$w.exit")"
  "$PW" clean "$w" --force >/dev/null 2>&1
done
check "summary fences bash commands" yes "$(truthy grep -q '```bash' "$(logs)"/w-success-*.summary.md)"

echo "== tmpdir per worker"
mode success
expected_tmpdir="$PI_PILOT_HOME/tmp/app/tmpw"
"$PW" spawn tmpw $T >/dev/null 2>&1
check "tmpdir spawn exit 0" 0 "$?"
check "last-tmpdir matches private dir" "$expected_tmpdir" "$(cat "$B/last-tmpdir" 2>/dev/null)"
check "tmpdir directory exists" yes "$(truthy test -d "$expected_tmpdir")"
check "runtime note mentions tmpdir" yes "$(truthy grep -qF "$expected_tmpdir" "$B/last-pi-args")"
"$PW" clean tmpw --force >/dev/null 2>&1
check "clean removes tmpdir" no "$(truthy test -d "$expected_tmpdir")"

echo "== workers are isolated from the live state"
mkdir -p "$PI_PILOT_HOME/state"
printf 'tier\topencode-go/glm-5.3-flash\tmechanical\n' > "$PI_PILOT_HOME/models.conf"
echo keep > "$PI_PILOT_HOME/state/sentinel"
mode wipe
"$PW" spawn iso $T >/dev/null 2>&1; check "iso spawn exit 0" 0 "$?"
check "iso worker home is private" "$PI_PILOT_HOME/tmp/app/iso/pi-pilot-home" "$(sed -n 1p "$B/last-worker-env")"
check "iso live home announced" "$PI_PILOT_HOME" "$(sed -n 2p "$B/last-worker-env")"
check "iso worker repo announced" "$WORK/repos/app" "$(sed -n 3p "$B/last-worker-env")"
check "iso live policy survives" yes "$(truthy test -f "$PI_PILOT_HOME/models.conf")"
check "iso live state survives" keep "$(cat "$PI_PILOT_HOME/state/sentinel" 2>/dev/null)"
mode success
"$PW" send iso --message again >/dev/null 2>&1
check "iso send keeps private home" "$PI_PILOT_HOME/tmp/app/iso/pi-pilot-home" "$(sed -n 1p "$B/last-worker-env")"
"$PW" clean iso --force >/dev/null 2>&1
PI_PILOT_LIVE_HOME="$PI_PILOT_HOME" "$PW" models show >/dev/null 2>&1; check "iso live home refused" 65 "$?"
PI_PILOT_LIVE_HOME="$WORK" "$PW" models show >/dev/null 2>&1; check "iso other home allowed" 0 "$?"
PI_PILOT_WORKER_REPO="$WORK/repos/app" "$PW" spawn iso2 $T >/dev/null 2>&1; check "iso own repo refused" 65 "$?"
check "iso refusal creates no branch" no "$(truthy git rev-parse -q --verify refs/heads/agent/iso2)"
rm -f "$PI_PILOT_HOME/models.conf"; rm -rf "$PI_PILOT_HOME/state"

echo "== argument validation"
timeout_run 5 "$PW" spawn x --task >/dev/null 2>&1; check "spawn with missing option value" 64 "$?"
timeout_run 5 "$PW" clean x --repo >/dev/null 2>&1; check "clean with missing option value" 64 "$?"
"$PW" spawn inj $T --base --output=/tmp/x >/dev/null 2>&1; check "--base starting with '-'" 65 "$?"
"$PW" spawn ../x $T >/dev/null 2>&1; check "worker name with '..'" 65 "$?"
"$PW" spawn m --task "$WORK/task.md" --model opencode-go/muse-spark-1.3-contributor >/dev/null 2>&1; check "muse spark rejected" 65 "$?"
(cd "$WORK" && "$PW" spawn x $T >/dev/null 2>&1); check "outside a git repo" 65 "$?"

if command -v tmux >/dev/null 2>&1; then
  echo "== tmux mode"
  mode garbage_mid
  "$PW" spawn tm $T --tmux >/dev/null 2>&1; check "tmux spawn" 0 "$?"
  check "status lists tmux worker" yes "$(truthy sh -c "'$PW' status | grep -qE '^app +tm '")"
  timeout_run 60 "$PW" wait tm >/dev/null 2>&1; check "tmux wait exit code" 0 "$?"
  check "tmux log kept every event" 3 "$(grep -c tool_execution_start "$(logs)"/tm-*.jsonl)"
  "$PW" clean tm --force >/dev/null 2>&1
  check "tmux session removed" no "$(truthy tmux has-session -t "=pi-app-tm")"
else
  echo "== tmux mode (skipped: tmux not installed)"
fi

echo "== spawn/wait race"
mode success
( "$PW" spawn race $T >/dev/null 2>&1 & )
timeout_run 30 "$PW" wait race >/dev/null 2>&1; check "wait right after background spawn" 0 "$?"
"$PW" clean race --force >/dev/null 2>&1

echo "== stale PID is never killed"
mode success; "$PW" spawn st $T >/dev/null 2>&1
sleep 300 & victim=$!
rm -f "$(logs)/st.exit"; echo "$victim" > "$(logs)/st.pid"
touch -t 202001010000 "$(logs)"/st-*.meta
check "stale run reported as dead" dead "$("$PW" status | awk '$2=="st"{print $5}')"
"$PW" clean st --force >/dev/null 2>&1
check "unrelated process survives clean --force" yes "$(truthy kill -0 "$victim")"
kill "$victim" 2>/dev/null; wait "$victim" 2>/dev/null

echo "== clean --force stops a running worker"
rm -f "$B/child.pid"; mode sleep; "$PW" spawn run $T >/dev/null 2>&1 & sp=$!
wait_line "$(logs)/run.pid" 2; wait_line "$B/child.pid" 1
pipid=$(sed -n 2p "$(logs)/run.pid"); child=$(cat "$B/child.pid" 2>/dev/null)
check "pi process running before clean" yes "$(truthy kill -0 "$pipid")"
check "pi child running before clean" yes "$(truthy kill -0 "$child")"
"$PW" clean run >/dev/null 2>&1; check "clean refuses a running worker" 65 "$?"
"$PW" clean run --force >/dev/null 2>&1; check "clean --force on running worker" 0 "$?"
sleep 0.5
check "pi process terminated" no "$(truthy kill -0 "$pipid")"
check "pi child process terminated" no "$(truthy kill -0 "$child")"
wait "$sp" 2>/dev/null

echo "== watchdog limits"
mode success; "$PW" spawn wd1 $T >/dev/null 2>&1; check "wd default spawn exit 0" 0 "$?"
check "wd extension loaded by default" yes "$(truthy grep -qF "$REPO_DIR/extensions/pi-pilot-watchdog.ts" "$B/last-pi-args")"
check "wd default warn 5 min" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_WARN_MS=300000' "$B/last-watchdog-env")"
check "wd role tools passed" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_TOOLS=read,bash,edit,write,grep,find,ls' "$B/last-watchdog-env")"
check "wd default cut 10 min" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_CUT_MS=600000' "$B/last-watchdog-env")"
check "wd log path under logs" yes "$(truthy grep -q "^PI_PILOT_WATCHDOG_LOG=$(logs)/wd1-.*\.watchdog\.jsonl$" "$B/last-watchdog-env")"
check "wd limits persisted" "5,10,13" "$(jq -r .limits "$PI_PILOT_HOME/teams/app/wd1/teammate.json")"
check "wd quiet run has no watchdog section" no "$(truthy grep -q '## Watchdog' "$(logs)"/wd1-*.summary.md)"
"$PW" send wd1 --message "again" >/dev/null 2>&1; check "wd send exit 0" 0 "$?"
check "wd send reuses limits" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_WARN_MS=300000' "$B/last-watchdog-env")"
"$PW" send wd1 --message "again" --limits 2,4,6 >/dev/null 2>&1; check "wd send override exit 0" 0 "$?"
check "wd send override applies" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_WARN_MS=120000' "$B/last-watchdog-env")"
"$PW" send wd1 --message "again" --limits 9,1,2 >/dev/null 2>&1; check "wd send bad limits exits 64" 64 "$?"
"$PW" clean wd1 --force >/dev/null 2>&1
"$PW" spawn wd2 $T --limits off >/dev/null 2>&1; check "wd off exit 0" 0 "$?"
check "wd off loads no extension" no "$(truthy grep -q 'pi-pilot-watchdog' "$B/last-pi-args")"
check "wd off sets no env" yes "$(truthy test ! -s "$B/last-watchdog-env")"
"$PW" clean wd2 --force >/dev/null 2>&1
PI_PILOT_LIMITS=30s,1m,90s "$PW" spawn wd3 $T >/dev/null 2>&1; check "wd env default exit 0" 0 "$?"
check "wd env default seconds" yes "$(truthy grep -qx 'PI_PILOT_WATCHDOG_WARN_MS=30000' "$B/last-watchdog-env")"
"$PW" clean wd3 --force >/dev/null 2>&1
for bad in 5,10 10,5,13 0,1,2 5,10,x 5m,10q,13 ''; do
  "$PW" spawn wdbad $T --limits "$bad" >/dev/null 2>&1; check "wd invalid limits '$bad' exits 64" 64 "$?"
done
check "wd invalid limits create no worktree" no "$(truthy test -d "$PI_PILOT_HOME/worktrees/app/wdbad")"
rm -f "$B/child.pid"; mode sleep
start_s=$(date +%s)
"$PW" spawn wdkill $T --limits 1s,2s,3s >/dev/null 2>&1; code=$?
elapsed=$(( $(date +%s) - start_s ))
check "wd kill exits 3" 3 "$code"
check "wd kill within 15s" yes "$( [ "$elapsed" -lt 15 ] && echo yes || echo no)"
check "wd kill recorded in log" yes "$(truthy grep -q '"event":"kill"' "$(logs)"/wdkill-*.watchdog.jsonl)"
check "wd kill summary failure" yes "$(truthy grep -q 'watchdog: turn killed after 0m3s (limits 1s,2s,3s)' "$(logs)"/wdkill-*.summary.md)"
check "wd kill summary section" yes "$(truthy grep -q '## Watchdog (limits 1s,2s,3s)' "$(logs)"/wdkill-*.summary.md)"
sleep 0.5; check "wd kill terminated pi child" no "$(truthy kill -0 "$(cat "$B/child.pid" 2>/dev/null)")"
check "wd kill .exit is 3" 3 "$(cat "$(logs)/wdkill.exit")"
"$PW" clean wdkill --force >/dev/null 2>&1
# The kill limit (61-119s, never whole minutes) marks this run's timer, so the stray check below
# does not see the timers of real workers on the same machine.
wd_kill_s=$((61 + $$ % 59))
mode success; start_s=$(date +%s)
"$PW" spawn wdfast $T --limits "1s,2s,${wd_kill_s}s" >/dev/null 2>&1; check "wd timer does not delay a fast run (exit)" 0 "$?"
check "wd timer does not delay a fast run (time)" yes "$( [ $(( $(date +%s) - start_s )) -lt 10 ] && echo yes || echo no)"
check "wd no stray timer sleep" no "$(truthy pgrep -f "^sleep ${wd_kill_s}\$")"
"$PW" clean wdfast --force >/dev/null 2>&1

echo "== signals on a foreground run"
mode sleep; "$PW" spawn sig $T >/dev/null 2>&1 & sp=$!
wait_line "$(logs)/sig.pid" 2; pipid=$(sed -n 2p "$(logs)/sig.pid")
check "pi process running before TERM" yes "$(truthy kill -0 "$pipid")"
kill -TERM "$sp"; wait "$sp"; check "runner exits 143 on TERM" 143 "$?"
check ".exit records 143" 143 "$(cat "$(logs)/sig.exit")"
sleep 0.5; check "pi terminated after TERM" no "$(truthy kill -0 "$pipid")"
"$PW" clean sig --force >/dev/null 2>&1

echo "== clean integration safety"
mode success; "$PW" spawn ig $T >/dev/null 2>&1
W="$PI_PILOT_HOME/worktrees/app/ig"
git -C "$W" add -A && gitc -C "$W" commit -qm c1
"$PW" clean ig >/dev/null 2>&1; check "refuses unintegrated branch commit" 65 "$?"
printf '0000000000000000000000000000000000000bad\n' > .git/refs/heads/bad
"$PW" clean ig >/dev/null 2>&1; check "fails closed when rev-list errors" 65 "$?"
rm -f .git/refs/heads/bad
git -C "$W" checkout -q --detach && echo y > "$W/y" && git -C "$W" add y && gitc -C "$W" commit -qm detached
gitc merge -q --no-ff agent/ig -m m1
"$PW" clean ig >/dev/null 2>&1; check "refuses unintegrated detached commit" 65 "$?"
gitc merge -q --no-ff "$(git -C "$W" rev-parse HEAD)" -m m2
"$PW" clean ig >/dev/null 2>&1; check "cleans once everything is integrated" 0 "$?"
check "branch removed" no "$(truthy git show-ref --verify --quiet refs/heads/agent/ig)"

echo "== zero-data-retention policy"
mkrepo "$WORK/repos/acme-api"
(cd "$WORK/repos/acme-api" && "$PW" spawn z --task "$WORK/task.md" --model opencode-go/grok-4.7 >/dev/null 2>&1); check "ZDR repo by name substring" 65 "$?"
mkrepo "$WORK/repos/svc"
cd "$WORK/repos/svc" && git remote add origin git@github.com:example/Acme-Vault.git
"$PW" spawn z --task "$WORK/task.md" --model anthropic/claude-x >/dev/null 2>&1; check "ZDR repo by remote URL" 65 "$?"
mode success
"$PW" spawn z --task "$WORK/task.md" --model opencode-go/kimi-k2.7-code >/dev/null 2>&1; check "ZDR model allowed in ZDR repo" 0 "$?"
"$PW" clean z --force >/dev/null 2>&1

mkrepo "$WORK/repos/listed-app"
"$PW" models set zdr-repo Listed-App on >/dev/null 2>&1; check "zdr-repo set" 0 "$?"
(cd "$WORK/repos/listed-app" && "$PW" spawn z --task "$WORK/task.md" --model opencode-go/grok-4.7 >/dev/null 2>&1); check "zdr-repo rule protects the repo" 65 "$?"
"$PW" models set zdr-repo listed-app off >/dev/null 2>&1; check "zdr-repo off" 0 "$?"
check "zdr-repo rule removed" no "$(truthy grep -q '^zdr-repo' "$PI_PILOT_HOME/models.conf")"

echo "== extension providers"
# Still in the ZDR repo (remote Acme-Vault). copilot-auto exists only through an extension
# and borrows github-copilot's credentials; pi auth check does not know it.
echo 'export default function () {}' > "$WORK/ext.ts"
mkdir -p "$WORK/ext-dir"
echo not_ready > "$B/auth-copilot-auto"
"$PW" models set extension copilot-auto ext.ts >/dev/null 2>&1; check "extension path must be absolute" 64 "$?"
"$PW" models set extension copilot-auto "$WORK/ext.ts" github-copilot >/dev/null 2>&1; check "extension set" 0 "$?"
"$PW" spawn ex --task "$WORK/task.md" --model copilot-auto/auto >/dev/null 2>&1; check "extension model still needs ZDR in ZDR repo" 65 "$?"
"$PW" models set zdr copilot-auto/auto on >/dev/null 2>&1; check "zdr set" 0 "$?"
"$PW" spawn ex --task "$WORK/task.md" --model copilot-auto/auto >/dev/null 2>&1; check "extension model spawns with auth provider" 0 "$?"
check "extension passed with -e" yes "$(truthy grep -qF -- "--extension $WORK/ext.ts" "$B/last-pi-args")"
check "other extensions still disabled" yes "$(truthy grep -qF -- '--no-extensions' "$B/last-pi-args")"
"$PW" clean ex --force >/dev/null 2>&1
"$PW" spawn exts --task "$WORK/task.md" --model copilot-auto/auto \
  --extension npm:pi-web-access --extension "$WORK/ext-dir" --extension "$WORK/ext.ts" >/dev/null 2>&1
check "worker-specific extensions spawn" 0 "$?"
check "npm extension passed to Pi" yes "$(truthy grep -qF -- '--extension npm:pi-web-access' "$B/last-pi-args")"
check "directory extension passed to Pi" yes "$(truthy grep -qF -- "--extension $WORK/ext-dir" "$B/last-pi-args")"
check "provider extension deduplicated" 1 "$(grep -oF -- "--extension $WORK/ext.ts" "$B/last-pi-args" | wc -l | tr -d ' ')"
check "worker extensions keep defaults disabled" yes "$(truthy grep -qF -- '--no-extensions' "$B/last-pi-args")"
check "worker extension sources persisted as JSON array" yes "$(truthy jq -e --arg dir "$WORK/ext-dir" --arg file "$WORK/ext.ts" '.extensions == ["npm:pi-web-access", $dir, $file]' "$PI_PILOT_HOME/teams/svc/exts/teammate.json")"
"$PW" send exts --message "follow-up" >/dev/null 2>&1
check "send reuses worker extensions" 0 "$?"
check "send passes npm extension again" yes "$(truthy grep -qF -- '--extension npm:pi-web-access' "$B/last-pi-args")"
check "send passes directory extension again" yes "$(truthy grep -qF -- "--extension $WORK/ext-dir" "$B/last-pi-args")"
check "send deduplicates provider extension" 1 "$(grep -oF -- "--extension $WORK/ext.ts" "$B/last-pi-args" | wc -l | tr -d ' ')"
"$PW" clean exts --force >/dev/null 2>&1
"$PW" spawn badext --task "$WORK/task.md" --model opencode-go/kimi-k2.7-code --extension foo:bar >/dev/null 2>&1
check "invalid worker extension exits 64" 64 "$?"
check "invalid worker extension creates no worktree" no "$(truthy test -d "$PI_PILOT_HOME/worktrees/svc/badext")"
check "invalid worker extension creates no branch" no "$(truthy git show-ref --verify --quiet refs/heads/agent/badext)"
# An older installed clone (install.env) must not shadow this launcher's own library.
old="$WORK/old-clone"; mkdir -p "$old/lib"; echo 0.0.1 > "$old/VERSION"
echo 'models_conf_path() { :; }' > "$old/lib/pi-pilot-models.sh"
printf 'REPO_DIR=%s\nMODE=symlink\n' "$old" > "$PI_PILOT_HOME/install.env"
"$PW" spawn ox --task "$WORK/task.md" --model copilot-auto/auto >/dev/null 2>&1; check "own library wins over installed clone" 0 "$?"
rm -f "$PI_PILOT_HOME/install.env"; rm -rf "$old"
"$PW" clean ox --force >/dev/null 2>&1
"$PW" spawn nx --task "$WORK/task.md" --model opencode-go/kimi-k2.7-code >/dev/null 2>&1
check "extension not loaded for other providers" no "$(truthy sh -c 'grep -o -- "--extension [^ ]*" "$1" | grep -v pi-pilot-watchdog' _ "$B/last-pi-args")"
"$PW" clean nx --force >/dev/null 2>&1
mv "$WORK/ext.ts" "$WORK/ext.moved"
"$PW" spawn mx --task "$WORK/task.md" --model copilot-auto/auto >/dev/null 2>&1; check "missing extension file refused" 65 "$?"
mv "$WORK/ext.moved" "$WORK/ext.ts"
"$PW" models set extension copilot-auto none >/dev/null 2>&1
"$PW" spawn na --task "$WORK/task.md" --model copilot-auto/auto >/dev/null 2>&1; check "without the rule its own auth is checked" 65 "$?"
"$PW" models set zdr copilot-auto/auto off >/dev/null 2>&1
check "zdr rule removed" no "$(truthy grep -q '^zdr' "$PI_PILOT_HOME/models.conf")"
rm -f "$B/auth-copilot-auto"

echo "== env-configured local provider"
# llama.cpp is configured only through env vars: pi auth check answers provider_not_found.
echo not_ready > "$B/auth-llama.cpp"
echo provider_not_found > "$B/auth-reason-llama.cpp"
"$PW" spawn lc --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1; check "local provider_not_found refused while not local" 65 "$?"
"$PW" models set local llama.cpp on >/dev/null 2>&1
"$PW" spawn lc --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1; check "local provider_not_found spawns" 0 "$?"
"$PW" clean lc --force >/dev/null 2>&1
# The provider itself is a Pi built-in extension, which --no-extensions turns off.
"$PW" models set extension llama.cpp builtin: >/dev/null 2>&1; check "empty builtin source refused" 64 "$?"
"$PW" models set extension llama.cpp builtin:llama.cpp >/dev/null 2>&1; check "builtin extension source accepted" 0 "$?"
"$PW" spawn lcb --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1; check "builtin extension provider spawns" 0 "$?"
check "builtin extension passed to Pi" yes "$(truthy grep -qF -- '--extension builtin:llama.cpp' "$B/last-pi-args")"
check "builtin extension keeps defaults disabled" yes "$(truthy grep -qF -- '--no-extensions' "$B/last-pi-args")"
"$PW" clean lcb --force >/dev/null 2>&1
echo "== worker extensions (every worker)"
"$PW" models set worker-extension relative.ts on >/dev/null 2>&1; check "worker-extension relative path refused" 64 "$?"
"$PW" models set worker-extension npm:pi-lens maybe >/dev/null 2>&1; check "worker-extension bad value refused" 64 "$?"
"$PW" models set worker-extension npm:pi-lens on >/dev/null 2>&1; check "worker-extension set" 0 "$?"
"$PW" models set worker-extension npm:pi-lens on >/dev/null 2>&1
check "worker-extension rule written once" 1 "$(grep -c '^worker-extension	npm:pi-lens$' "$PI_PILOT_HOME/models.conf")"
"$PW" spawn lcl --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1; check "worker-extension local spawn" 0 "$?"
check "worker-extension passed on local" yes "$(truthy grep -qF -- '--extension npm:pi-lens' "$B/last-pi-args")"
check "pi-lens retains injections on local" yes "$(truthy grep -qF -- '--lens-retain-injections' "$B/last-pi-args")"
"$PW" clean lcl --force >/dev/null 2>&1
"$PW" spawn lcc --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1; check "worker-extension cloud spawn" 0 "$?"
check "worker-extension passed on cloud" yes "$(truthy grep -qF -- '--extension npm:pi-lens' "$B/last-pi-args")"
check "pi-lens no retain flag on cloud" no "$(truthy grep -qF -- '--lens-retain-injections' "$B/last-pi-args")"
"$PW" clean lcc --force >/dev/null 2>&1
"$PW" spawn lcd --task "$WORK/task.md" --model opencode-go/glm-5.3-flash --extension npm:pi-lens >/dev/null 2>&1
check "worker-extension not duplicated by --extension" 1 "$(grep -o -- '--extension npm:pi-lens' "$B/last-pi-args" | wc -l | tr -d ' ')"
"$PW" clean lcd --force >/dev/null 2>&1
"$PW" models set worker-extension npm:pi-lens off >/dev/null 2>&1; check "worker-extension off" 0 "$?"
check "worker-extension rule removed" no "$(truthy grep -q '^worker-extension' "$PI_PILOT_HOME/models.conf")"
"$PW" spawn lco --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1
check "no pi-lens after off" no "$(truthy grep -qF -- 'pi-lens' "$B/last-pi-args")"
"$PW" clean lco --force >/dev/null 2>&1
"$PW" models set extension llama.cpp none >/dev/null 2>&1
echo auth_failed > "$B/auth-reason-llama.cpp"
"$PW" spawn lc2 --task "$WORK/task.md" --model llama.cpp/ornith-1.0-9b >/dev/null 2>&1; check "local not_ready for another reason refused" 65 "$?"
"$PW" models set local llama.cpp off >/dev/null 2>&1
rm -f "$B/auth-llama.cpp" "$B/auth-reason-llama.cpp"

echo "== repo name collision"
mkrepo "$WORK/repos/other/app"
cd "$WORK/repos/other/app"
"$PW" spawn col $T >/dev/null 2>&1; check "second repo with same name refused" 65 "$?"
check "no branch created on refusal" no "$(truthy git show-ref --verify --quiet refs/heads/agent/col)"

echo "== ZDR expiry dates"
mkrepo "$WORK/repos/zdr-test"
cd "$WORK/repos/zdr-test" || exit 1
env PI_PILOT_ZDR_REPOS="zdr-test" PI_PILOT_ZDR_MODELS="glm-5.3-flash@2000-01-01" "$PW" spawn exp --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>"$WORK/exp.err"
check "expired ZDR entry rejected" 65 "$?"
check "expired stderr mentions expired" yes "$(truthy grep -q 'expired' "$WORK/exp.err")"
env PI_PILOT_ZDR_REPOS="zdr-test" PI_PILOT_ZDR_MODELS="glm-5.3-flash@2999-12-31" "$PW" spawn fut --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "future ZDR entry allowed" 0 "$?"
"$PW" clean fut --force >/dev/null 2>&1
env PI_PILOT_ZDR_REPOS="zdr-test" PI_PILOT_ZDR_MODELS="glm-5.3-flash" "$PW" spawn nod --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "dateless ZDR entry allowed" 0 "$?"
"$PW" clean nod --force >/dev/null 2>&1
mkrepo "$WORK/repos/safe"
cd "$WORK/repos/safe" || exit 1
env PI_PILOT_ZDR_REPOS="zdr-test" PI_PILOT_ZDR_MODELS="glm-5.3-flash@2000-01-01" "$PW" spawn unprot --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "expired entry in unprotected repo allowed" 0 "$?"
"$PW" clean unprot --force >/dev/null 2>&1

echo "== read-only research tasks"
printf '\n\n# Research: test\nFind things\n' > "$WORK/research-task.md"
printf '# Task\nDo it\n' > "$WORK/change-task.md"
cd "$WORK/repos/app" || exit 1
mode research_modify
"$PW" spawn rv --task "$WORK/research-task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "research run with changes exits 3" 3 "$?"
rsum=$(echo "$(logs)"/rv-*.summary.md)
check "research summary reports contract violation" yes "$(truthy grep -qi 'contract violation' "$rsum")"
"$PW" clean rv --force >/dev/null 2>&1
mode success_nochanges
"$PW" spawn rc --task "$WORK/research-task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "research run with no changes exits 0" 0 "$?"
"$PW" clean rc --force >/dev/null 2>&1
mode success
"$PW" spawn cv --task "$WORK/change-task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "change run with changes exits 0" 0 "$?"
csum=$(echo "$(logs)"/cv-*.summary.md)
check "change summary has no contract violation" no "$(truthy grep -qi 'contract violation' "$csum")"
"$PW" clean cv --force >/dev/null 2>&1
mode success_nochanges
env PI_PILOT_TOOLS="read,bash,edit,write,grep,find,ls" "$PW" spawn rt --task "$WORK/research-task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "research run invoked" 0 "$?"
check "research tools restricted" yes "$(truthy grep -qE -- '--tools read,bash,grep,find,ls( |$)' "$B/last-pi-args")"
"$PW" clean rt --force >/dev/null 2>&1

echo "== auth failure hints"
cd "$WORK/repos/app" || exit 1
mode authexpired
"$PW" spawn ahe --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "auth expired run exits 3" 3 "$?"
asum=$(echo "$(logs)"/ahe-*.summary.md)
check "auth expired summary has Credentials" yes "$(truthy grep -q 'Credentials:' "$asum")"
check "auth expired summary mentions expired" yes "$(truthy grep -q 'expired' "$asum")"
"$PW" clean ahe --force >/dev/null 2>&1
mode authinvalid
"$PW" spawn ahi --task "$WORK/task.md" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "auth invalid run exits 3" 3 "$?"
aisum=$(echo "$(logs)"/ahi-*.summary.md)
check "auth invalid summary has Credentials" yes "$(truthy grep -q 'Credentials:' "$aisum")"
check "auth invalid summary mentions invalid" yes "$(truthy grep -q 'invalid' "$aisum")"
"$PW" clean ahi --force >/dev/null 2>&1

echo "== prune"
setup_prune() {
  local h="$PI_PILOT_HOME"
  mkdir -p "$h/logs/pruneapp" "$h/tasks/pruneapp" "$h/drafts/pruneapp" \
           "$h/worktrees/pruneapp/worker-with-wt" "$h/logs/other"
  echo "root" > "$h/logs/pruneapp/.repo-root"
  echo "old log" > "$h/logs/pruneapp/old.log"
  echo "recent log" > "$h/logs/pruneapp/recent.log"
  echo "old jsonl" > "$h/logs/pruneapp/worker-with-wt-20260101-000000.jsonl"
  echo "latest" > "$h/logs/pruneapp/worker-with-wt.latest"
  echo "other" > "$h/logs/pruneapp/worker-with-wt-other.jsonl"
  echo "old task" > "$h/tasks/pruneapp/old-20260101-000000.md"
  echo "recent task" > "$h/tasks/pruneapp/recent-20261024-000000.md"
  echo "old draft" > "$h/drafts/pruneapp/old.md"
  echo "recent draft" > "$h/drafts/pruneapp/recent.md"
  echo "other old log" > "$h/logs/other/other.log"
  touch -t 202501010000 "$h/logs/pruneapp/old.log" \
    "$h/logs/pruneapp/worker-with-wt-20260101-000000.jsonl" \
    "$h/logs/pruneapp/worker-with-wt-other.jsonl" \
    "$h/tasks/pruneapp/old-20260101-000000.md" \
    "$h/drafts/pruneapp/old.md" \
    "$h/logs/other/other.log"
}
setup_prune
out=$("$PW" prune --repo pruneapp --older-than 30 --dry-run 2>&1)
check "prune dry-run keeps old.log" yes "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/old.log")"
check "prune dry-run lists old.log" yes "$(truthy grep -q 'old.log' <<< "$out")"
check "prune dry-run lists would be reclaimed" yes "$(truthy grep -q 'would be reclaimed' <<< "$out")"
out=$("$PW" prune --repo pruneapp --older-than 30 2>&1)
check "prune removes old.log" no "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/old.log")"
check "prune keeps recent.log" yes "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/recent.log")"
check "prune keeps .repo-root" yes "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/.repo-root")"
check "prune keeps worker jsonl" yes "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/worker-with-wt-20260101-000000.jsonl")"
check "prune keeps worker .latest" yes "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/worker-with-wt.latest")"
check "prune removes worker-other.jsonl" no "$(truthy test -f "$PI_PILOT_HOME/logs/pruneapp/worker-with-wt-other.jsonl")"
check "prune removes old task" no "$(truthy test -f "$PI_PILOT_HOME/tasks/pruneapp/old-20260101-000000.md")"
check "prune keeps recent task" yes "$(truthy test -f "$PI_PILOT_HOME/tasks/pruneapp/recent-20261024-000000.md")"
check "prune removes old draft" no "$(truthy test -f "$PI_PILOT_HOME/drafts/pruneapp/old.md")"
check "prune keeps recent draft" yes "$(truthy test -f "$PI_PILOT_HOME/drafts/pruneapp/recent.md")"
check "prune reports reclaimed" yes "$(truthy grep -q 'reclaimed' <<< "$out")"
check "prune --repo scoping" yes "$(truthy test -f "$PI_PILOT_HOME/logs/other/other.log")"
"$PW" prune --older-than bad >/dev/null 2>&1; check "prune invalid older-than" 64 "$?"

echo "== prune with no worktrees directory"
rm -rf "$PI_PILOT_HOME/worktrees"
mkdir -p "$PI_PILOT_HOME/logs/nowt" "$PI_PILOT_HOME/tasks/nowt" "$PI_PILOT_HOME/drafts/nowt"
echo "root" > "$PI_PILOT_HOME/logs/nowt/.repo-root"
echo "old orphan log" > "$PI_PILOT_HOME/logs/nowt/orphan.log"
echo "old orphan task" > "$PI_PILOT_HOME/tasks/nowt/orphan-20260101-000000.md"
echo "old orphan draft" > "$PI_PILOT_HOME/drafts/nowt/orphan.md"
touch -t 202501010000 "$PI_PILOT_HOME/logs/nowt/orphan.log" \
  "$PI_PILOT_HOME/tasks/nowt/orphan-20260101-000000.md" \
  "$PI_PILOT_HOME/drafts/nowt/orphan.md"
"$PW" prune --repo nowt --older-than 30 >/dev/null 2>&1; check "prune no worktrees exit" 0 "$?"
check "prune no worktrees removes orphan log" no "$(truthy test -f "$PI_PILOT_HOME/logs/nowt/orphan.log")"
check "prune no worktrees removes orphan task" no "$(truthy test -f "$PI_PILOT_HOME/tasks/nowt/orphan-20260101-000000.md")"
check "prune no worktrees removes orphan draft" no "$(truthy test -f "$PI_PILOT_HOME/drafts/nowt/orphan.md")"

echo "== usage"
usage_home=$(mktemp -d)
export PI_PILOT_HOME="$usage_home"
mkdir -p "$PI_PILOT_HOME/logs/usageapp" "$PI_PILOT_HOME/logs/usageother"
cat > "$PI_PILOT_HOME/logs/usageapp/w1-20260901-120000.summary.md" <<'EOF'
# Pi worker: w1
- Repo: usageapp
- Model: opencode-go/glm-5.3-flash
- Exit code: 0
- Tokens: in 10, out 5
- Cost (USD): 0.0001
EOF
cat > "$PI_PILOT_HOME/logs/usageapp/w2-20261015-120000.summary.md" <<'EOF'
# Pi worker: w2
- Model: opencode-go/kimi-k2.7-code
- Exit code: 3
- Tokens: in 20, out 10
- Cost (USD): 0.0002
EOF
cat > "$PI_PILOT_HOME/logs/usageother/w3-20261020-120000.summary.md" <<'EOF'
# Pi worker: w3
- Model: opencode-go/glm-5.3-flash
- Exit code: 7
- Tokens: in 30, out 15
- Cost (USD): 0.0003
EOF
out=$("$PW" usage 2>&1)
check "usage total runs" 3 "$(echo "$out" | awk '$1=="total" {print $2}')"
check "usage total in" 60 "$(echo "$out" | awk '$1=="total" {print $3}')"
check "usage total out" 30 "$(echo "$out" | awk '$1=="total" {print $4}')"
check "usage total cost" 0.0006 "$(echo "$out" | awk '$1=="total" {print $5}')"
check "usage repo usageapp runs" 2 "$(echo "$out" | awk '$1=="usageapp" {print $2}')"
check "usage model glm-5.3-flash runs" 2 "$(echo "$out" | awk '$1=="opencode-go/glm-5.3-flash" {print $2}')"
check "usage month 2026-10 runs" 2 "$(echo "$out" | awk '$1=="2026-10" {print $2}')"
check "usage failures exit 3" 1 "$(echo "$out" | awk '/^exit 3:/ {print $3}')"
check "usage failures exit 7" 1 "$(echo "$out" | awk '/^exit 7:/ {print $3}')"
out=$("$PW" usage --since 2026-10-01 2>&1)
check "usage since total runs" 2 "$(echo "$out" | awk '$1=="total" {print $2}')"
check "usage since total in" 50 "$(echo "$out" | awk '$1=="total" {print $3}')"
check "usage since no 2026-09" '' "$(echo "$out" | awk '$1=="2026-09" {print $2}')"
out=$("$PW" usage --repo usageapp 2>&1)
check "usage repo filter total runs" 2 "$(echo "$out" | awk '$1=="total" {print $2}')"
check "usage repo filter no usageother" '' "$(echo "$out" | awk '$1=="usageother" {print $2}')"
check "usage repo filter failures exit 3" 1 "$(echo "$out" | awk '/^exit 3:/ {print $3}')"
check "usage repo filter no exit 7" '' "$(echo "$out" | awk '/^exit 7:/ {print $3}')"
tmp=$(mktemp -d)
PI_PILOT_HOME="$tmp" "$PW" usage >/dev/null 2>&1; check "usage empty exit" 0 "$?"
out=$(PI_PILOT_HOME="$tmp" "$PW" usage 2>&1)
check "usage empty says no runs" yes "$(truthy grep -q '^no runs$' <<< "$out")"
rm -rf "$tmp" "$usage_home"
export PI_PILOT_HOME="$WORK/home"

echo "== version"
out=$("$PW" version 2>&1); code=$?
check "version exit 0" 0 "$code"
check "version line" "pi-pilot $(tr -d ' \n' < "$REPO_DIR/VERSION") ($(git -C "$REPO_DIR" rev-parse --short HEAD))" "$(printf '%s\n' "$out" | head -n 1)"
lnk="$WORK/linkbin"; mkdir -p "$lnk"; ln -s "$PW" "$lnk/pi-pilot"
check "version via symlink" "$(printf '%s\n' "$out" | head -n 1)" "$("$lnk/pi-pilot" version 2>&1 | head -n 1)"
check "version with bad PI_PILOT_REPO_DIR exits 65" 65 "$(PI_PILOT_REPO_DIR="$WORK/nope" "$PW" version >/dev/null 2>&1; echo $?)"

echo "== self-update"
U="$WORK/upd"; mkdir -p "$U"
git init -q --bare -b main "$U/origin.git"
git clone -q "$U/origin.git" "$U/seed" 2>/dev/null
printf '#!/bin/sh\necho reinstalled > "$(dirname "$0")/.reinstalled"\n' > "$U/seed/install.sh"
chmod +x "$U/seed/install.sh"
release() { # version
  echo "$1" > "$U/seed/VERSION"
  gitc -C "$U/seed" add -A && gitc -C "$U/seed" commit -qm "chore: release $1" \
    && git -C "$U/seed" tag "v$1" && git -C "$U/seed" push -q origin main "v$1" 2>/dev/null
}
release 0.1.0
git clone -q "$U/origin.git" "$U/clone"
C="$U/clone"
upd() { PI_PILOT_REPO_DIR="$C" PI_PILOT_UPDATE_INTERVAL=0 "$PW" self-update "$@"; }
rm -rf "$PI_PILOT_HOME/state"

out=$(upd 2>&1); check "up to date exit 0" 0 "$?"
check "up to date message" yes "$(truthy grep -q 'up to date (0.1.0)' <<<"$out")"

release 0.2.0
out=$(upd --check 2>&1); check "check exit 0" 0 "$?"
check "check reports tag" yes "$(truthy grep -q 'update available: v0.2.0' <<<"$out")"
check "check applies nothing" 0.1.0 "$(cat "$C/VERSION")"

out=$(upd 2>&1); check "update exit 0" 0 "$?"
check "updated to 0.2.0" 0.2.0 "$(cat "$C/VERSION")"
check "update message" yes "$(truthy grep -q 'updated 0.1.0 → 0.2.0' <<<"$out")"
check "still on main" main "$(git -C "$C" symbolic-ref --short HEAD)"
check "version after update" "pi-pilot 0.2.0" "$(PI_PILOT_REPO_DIR="$C" "$PW" version | head -n 1 | sed 's/ (.*//')"

release 0.3.0
echo local >> "$C/install.sh"
upd >/dev/null 2>&1; check "dirty tree refused (65)" 65 "$?"
check "dirty tree untouched" 0.2.0 "$(cat "$C/VERSION")"
check "status recorded" yes "$(truthy grep -q 'v0.3.0' "$PI_PILOT_HOME/state/update-status")"
check "version shows pending update" yes "$(truthy grep -q 'not applied' <<<"$(PI_PILOT_REPO_DIR="$C" "$PW" version)")"
git -C "$C" checkout -q -- install.sh
touch "$C/untracked.txt"

git -C "$C" switch -q -c feature
upd >/dev/null 2>&1; check "other branch refused (65)" 65 "$?"
out=$(upd --auto 2>&1); check "auto other branch exit 0" 0 "$?"
check "auto other branch notice" yes "$(truthy grep -q 'is on feature' <<<"$out")"
check "auto notice not repeated" "" "$(upd --auto 2>&1)"
git -C "$C" switch -q -c dev
rm -f "$PI_PILOT_HOME/state/update-notice"
check "auto on dev is silent" "" "$(upd --auto 2>&1)"
git -C "$C" switch -q main

gitc -C "$C" commit -q --allow-empty -m "local"
upd >/dev/null 2>&1; check "diverged refused (65)" 65 "$?"
git -C "$C" reset -q --hard v0.2.0

out=$(upd 2>&1); check "update with untracked file" 0.3.0 "$(cat "$C/VERSION")"

release 0.4.0
printf 'REPO_DIR=%s\nMODE=copy\n' "$C" > "$PI_PILOT_HOME/install.env"
PI_PILOT_UPDATE_INTERVAL=0 "$PW" self-update >/dev/null 2>&1
check "copy mode updated" 0.4.0 "$(cat "$C/VERSION")"
check "copy mode re-ran install.sh" yes "$(truthy test -f "$C/.reinstalled")"
rm -f "$PI_PILOT_HOME/install.env" "$C/.reinstalled"

mkdir -p "$U/seed/scripts"
printf '#!/bin/sh\necho "$PI_PILOT_FROM_VERSION" > "$PI_PILOT_REPO_DIR/.post-update-ran"\n' > "$U/seed/scripts/post-update"
chmod +x "$U/seed/scripts/post-update"
release 0.5.0
out=$(upd 2>&1); check "post-update update exit 0" 0 "$?"
check "post-update ran with from-version" "0.4.0" "$(cat "$C/.post-update-ran" 2>/dev/null)"
rm -f "$C/.post-update-ran"
printf '#!/bin/sh\nexit 1\n' > "$U/seed/scripts/post-update"
release 0.6.0
out=$(upd 2>&1); check "failing post-update exits 65" 65 "$?"
check "failing post-update still updated" 0.6.0 "$(cat "$C/VERSION")"
check "failing post-update message" yes "$(truthy grep -q 'post-update step failed' <<<"$out")"
out=$(upd --auto 2>&1); check "auto after failing post-update exit 0" 0 "$?"

git -C "$C" remote set-url origin "$U/missing.git"
rm -rf "$PI_PILOT_HOME/state"
upd >/dev/null 2>&1; check "unreachable origin refused (65)" 65 "$?"
out=$(upd --auto 2>&1); check "auto unreachable exit 0" 0 "$?"
check "auto unreachable notice" yes "$(truthy grep -q 'cannot reach origin' <<<"$out")"

rm -rf "$PI_PILOT_HOME/state"
PI_PILOT_REPO_DIR="$C" "$PW" self-update --auto >/dev/null 2>&1
rm -f "$PI_PILOT_HOME/state/update-notice"
check "throttled second auto run is silent" "" "$(PI_PILOT_REPO_DIR="$C" "$PW" self-update --auto 2>&1)"

rm -rf "$PI_PILOT_HOME/state"
check "AUTO_UPDATE=0 silent" "" "$(PI_PILOT_AUTO_UPDATE=0 upd --auto 2>&1)"
check "AUTO_UPDATE=0 no stamp" no "$(truthy test -f "$PI_PILOT_HOME/state/update-check")"
git -C "$C" remote set-url origin "$U/origin.git"

echo "== update / pin / unpin"
rm -rf "$PI_PILOT_HOME/state"
pp() { PI_PILOT_REPO_DIR="$C" PI_PILOT_UPDATE_INTERVAL=0 "$PW" "$@"; }
ver() { cat "$C/VERSION"; }
posts() { wc -l < "$C/.posts" 2>/dev/null | tr -d ' '; }
mkdir -p "$U/seed/bin"
printf '#!/bin/sh\ncmd_unpin() {\n:\n}\n' > "$U/seed/bin/pi-pilot"
printf '#!/bin/sh\necho ran >> "$PI_PILOT_REPO_DIR/.posts"\n' > "$U/seed/scripts/post-update"
release 0.7.0
release 0.8.0

out=$(pp update --check 2>&1); check "update --check exit 0" 0 "$?"
check "update --check reports tag" yes "$(truthy grep -q 'update available: v0.8.0 (run' <<<"$out")"
check "update --check applies nothing" 0.6.0 "$(ver)"

out=$(pp update 2>&1); check "update exit 0" 0 "$?"
check "updated to 0.8.0" 0.8.0 "$(ver)"
out=$(pp update 2>&1); check "update again exit 0" 0 "$?"
check "up to date message" yes "$(truthy grep -q 'up to date' <<<"$out")"

pp pin 1.2 >/dev/null 2>&1; check "pin 1.2 exits 64" 64 "$?"
pp pin abc >/dev/null 2>&1; check "pin abc exits 64" 64 "$?"
pp pin 0.7.0 0.8.0 >/dev/null 2>&1; check "pin two versions exits 64" 64 "$?"
pp pin "" >/dev/null 2>&1; check "pin empty exits 64" 64 "$?"
pp unpin x >/dev/null 2>&1; check "unpin with arg exits 64" 64 "$?"

out=$(pp pin 9.9.9 2>&1); check "pin 9.9.9 exits 65" 65 "$?"
check "pin 9.9.9 no release" yes "$(truthy grep -q 'no release v9.9.9' <<<"$out")"
out=$(pp pin 0.2.0 2>&1); check "pin 0.2.0 exits 65" 65 "$?"
check "pin 0.2.0 no launcher" yes "$(truthy grep -q 'no pi-pilot launcher' <<<"$out")"
check "branch still main" main "$(git -C "$C" symbolic-ref --short HEAD)"
check "VERSION still 0.8.0" 0.8.0 "$(ver)"

echo x >> "$C/install.sh"
pp pin 0.7.0 >/dev/null 2>&1; check "pin dirty exits 65" 65 "$?"
check "VERSION still 0.8.0" 0.8.0 "$(ver)"
git -C "$C" checkout -q -- install.sh

git -C "$C" switch -q -c topic
pp pin 0.7.0 >/dev/null 2>&1; check "pin on topic exits 65" 65 "$?"
git -C "$C" switch -q main
git -C "$C" branch -D topic

out=$(pp unpin 2>&1); check "unpin not pinned exit 0" 0 "$?"
check "unpin not pinned message" yes "$(truthy grep -q 'not pinned' <<<"$out")"

rm -f "$C/.posts"
out=$(pp pin v0.7.0 2>&1); check "pin v0.7.0 exit 0" 0 "$?"
check "pinned to v0.7.0" yes "$(truthy grep -q 'pinned to v0.7.0' <<<"$out")"
check "VERSION 0.7.0" 0.7.0 "$(ver)"
check "HEAD detached" no "$(truthy git -C "$C" symbolic-ref -q HEAD)"
check "posts is 1" 1 "$(posts)"

out=$(pp pin 0.7.0 2>&1); check "pin already pinned exit 0" 0 "$?"
check "already pinned message" yes "$(truthy grep -q 'already pinned' <<<"$out")"
check "posts still 1" 1 "$(posts)"

out=$(pp update --check 2>&1); check "update --check pinned exit 0" 0 "$?"
check "update --check pinned message" yes "$(truthy grep -q 'pinned to v0.7.0' <<<"$out")"
pp update >/dev/null 2>&1; check "update pinned exits 65" 65 "$?"
check "VERSION still 0.7.0" 0.7.0 "$(ver)"

git -C "$C" remote set-url origin "$U/missing.git"
out=$(pp self-update --auto 2>&1); check "auto pinned unreachable exit 0" 0 "$?"
check "auto pinned unreachable silent" "" "$out"
out=$(pp pin 0.8.0 2>&1); check "pin 0.8.0 while pinned exit 0" 0 "$?"
check "VERSION 0.8.0" 0.8.0 "$(ver)"
git -C "$C" remote set-url origin "$U/origin.git"

echo x >> "$C/install.sh"
pp unpin >/dev/null 2>&1; check "unpin dirty exits 65" 65 "$?"
check "HEAD still detached" no "$(truthy git -C "$C" symbolic-ref -q HEAD)"
git -C "$C" checkout -q -- install.sh

pp pin 0.7.0 >/dev/null 2>&1
release 0.9.0
rm -f "$C/.posts"
out=$(pp unpin 2>&1); check "unpin exit 0" 0 "$?"
check "unpin message" yes "$(truthy grep -q 'unpinned from v0.7.0; now on 0.9.0' <<<"$out")"
check "branch main" main "$(git -C "$C" symbolic-ref --short HEAD)"
check "VERSION 0.9.0" 0.9.0 "$(ver)"
check "posts is 1" 1 "$(posts)"

out=$(pp pin 2>&1); check "pin no arg exit 0" 0 "$?"
check "pinned to v0.9.0" yes "$(truthy grep -q 'pinned to v0.9.0' <<<"$out")"
out=$(pp update 2>&1); check "update pinned latest exit 0" 0 "$?"
check "up to date" yes "$(truthy grep -q 'up to date' <<<"$out")"

git -C "$C" remote set-url origin "$U/missing.git"
out=$(pp unpin 2>&1); check "unpin unreachable exit 65" 65 "$?"
check "unpin unreachable message" yes "$(truthy grep -q 'cannot reach origin' <<<"$out")"
check "branch main" main "$(git -C "$C" symbolic-ref --short HEAD)"
git -C "$C" remote set-url origin "$U/origin.git"

rm -rf "$PI_PILOT_HOME/state"; rm -f "$C/.posts"

echo "== hook session-start"
mkdir -p "$WORK/notgit"
hook() { printf '{"cwd":"%s"}' "$1" | PI_PILOT_REPO_DIR="$C" "$PW" hook session-start; }
out=$(PI_PILOT_AUTO_UPDATE=0 hook "$C"); check "hook exit 0" 0 "$?"
check "hook event name" SessionStart "$(jq -r .hookSpecificOutput.hookEventName <<<"$out" 2>/dev/null)"
check "hook reminder" yes "$(truthy grep -q 'Default: delegate' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
check "hook reminder has version" yes "$(truthy grep -q "pi-pilot v$(cat "$C/VERSION") is installed" <<<"$out")"
check "hook outside git silent" "" "$(PI_PILOT_AUTO_UPDATE=0 hook "$WORK/notgit")"

git -C "$C" remote set-url origin "$U/missing.git"
rm -rf "$PI_PILOT_HOME/state"
out=$(PI_PILOT_UPDATE_INTERVAL=0 hook "$WORK/notgit")
check "hook outside git reports update problem" yes "$(truthy grep -q 'cannot reach origin' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
check "hook outside git has no reminder" no "$(truthy grep -q 'Default: delegate' <<<"$out")"
git -C "$C" remote set-url origin "$U/origin.git"

out=$(printf 'not json' | PI_PILOT_REPO_DIR="$WORK/nope" PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start); check "hook bad input exit 0" 0 "$?"
check "hook bad input valid or empty" yes "$( [ -z "$out" ] || jq -e . <<<"$out" >/dev/null 2>&1 && echo yes || echo no)"
(cd "$C" && PI_PILOT_AUTO_UPDATE=0 PI_PILOT_REPO_DIR="$C" "$PW" hook session-start </dev/null) >"$WORK/hook-pwd.out"
check "hook falls back to PWD" yes "$(truthy grep -q 'Default: delegate' "$WORK/hook-pwd.out")"

printf 'NOTE-XYZ' > "$PI_PILOT_HOME/notes.md"
out=$(PI_PILOT_AUTO_UPDATE=0 hook "$C")
check "hook local notes header" yes "$(truthy grep -q 'pi-pilot local notes (' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
check "hook local notes content" yes "$(truthy grep -q 'NOTE-XYZ' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
rm -f "$PI_PILOT_HOME/notes.md"
out=$(PI_PILOT_AUTO_UPDATE=0 hook "$C")
check "hook no local notes" no "$(truthy grep -q 'pi-pilot local notes' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
yes | head -c 5000 > "$PI_PILOT_HOME/notes.md"
out=$(PI_PILOT_AUTO_UPDATE=0 hook "$C")
check "hook truncated notes" yes "$(truthy grep -q '(truncated:' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
rm -f "$PI_PILOT_HOME/notes.md"

echo "== state directory"
NH="$WORK/newhome"; mkdir -p "$NH"
check "default state dir" "$NH/.pi-pilot" "$(env -u PI_PILOT_HOME HOME="$NH" "$PW" _home)"
check "PI_PILOT_HOME honoured" "$WORK/otherhome" "$(PI_PILOT_HOME="$WORK/otherhome" "$PW" _home)"

echo "== teammates: roles"
TT="$WORK/teamtask.md"; printf '# Task: t\n' > "$TT"
tj() { cat "$PI_PILOT_HOME/teams/app/$1/teammate.json"; }
mode success_nochanges
"$PW" spawn r1 --role researcher --message "where is x?" >/dev/null 2>&1; check "spawn researcher exit 0" 0 "$?"
check "researcher role recorded" researcher "$(tj r1 | jq -r .role)"
check "researcher read access" read "$(tj r1 | jq -r .access)"
check "researcher tools" yes "$(truthy grep -qE -- '--tools read,bash,grep,find,ls( |$)' "$B/last-pi-args")"
check "system prompt file passed" yes "$(truthy grep -qF -- "--append-system-prompt $PI_PILOT_HOME/teams/app/r1/system.md" "$B/last-pi-args")"
check "default model from tier" yes "$(truthy grep -qF -- '--model opencode-go/glm-5.3-flash' "$B/last-pi-args")"
check "message became task copy" yes "$(truthy grep -qx 'where is x?' "$(ls -t "$PI_PILOT_HOME"/tasks/app/r1-*.md | head -n 1)")"
"$PW" spawn i1 --task "$TT" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "no --role on change task = implementer" implementer "$(tj i1 | jq -r .role)"
check "implementer tools" yes "$(truthy grep -qE -- '--tools read,bash,edit,write,grep,find,ls( |$)' "$B/last-pi-args")"
"$PW" spawn x1 --role nosuchrole --message hi >/dev/null 2>&1; check "unknown role exits 65" 65 "$?"
mkdir -p "$PI_PILOT_HOME/roles"
printf -- '---\nname: badrole\naccess: read\ntools: read,edit\ntier: normal\n---\nbody\n' > "$PI_PILOT_HOME/roles/badrole.md"
"$PW" spawn x2 --role badrole --message hi >/dev/null 2>&1; check "read role with edit exits 65" 65 "$?"
printf -- '---\nname: other\naccess: read\ntools: read\ntier: normal\n---\nbody\n' > "$PI_PILOT_HOME/roles/misnamed.md"
"$PW" spawn x3 --role misnamed --message hi >/dev/null 2>&1; check "role name mismatch exits 65" 65 "$?"
printf -- '---\nname: critic\naccess: read\ntools: read,grep\ntier: mechanical\n---\nOVERRIDE-MARK\n' > "$PI_PILOT_HOME/roles/critic.md"
printf 'EXTRA-MARK\n' > "$WORK/extra.md"
"$PW" spawn c1 --role critic --message review --prompt-file "$WORK/extra.md" >/dev/null 2>&1
check "user role overrides built-in" yes "$(truthy grep -q OVERRIDE-MARK "$PI_PILOT_HOME/teams/app/c1/system.md")"
check "prompt-file appended" yes "$(truthy grep -q EXTRA-MARK "$PI_PILOT_HOME/teams/app/c1/system.md")"
printf -- '---\nname: repl\naccess: read\ntools: read\ntier: normal\nprompt_mode: replace\n---\nREPLACE-MARK\n' > "$PI_PILOT_HOME/roles/repl.md"
"$PW" spawn p1 --role repl --message hi >/dev/null 2>&1
check "replace mode uses --system-prompt" yes "$(truthy grep -q -- '--system-prompt REPLACE-MARK' "$B/last-pi-args")"
"$PW" spawn x4 --task "$TT" --message hi --model opencode-go/glm-5.3-flash >/dev/null 2>&1; check "task and message exits 64" 64 "$?"
for w in r1 i1 c1 p1; do "$PW" clean "$w" --force >/dev/null 2>&1; done
check "clean removes teammate dir" no "$(truthy test -d "$PI_PILOT_HOME/teams/app/r1")"

echo "== teammates: turns"
: > "$B/pi-calls"
"$PW" spawn r2 --role researcher --message "q1" >/dev/null 2>&1
out=$("$PW" send r2 --message "q2" 2>&1); check "send exit 0" 0 "$?"
check "send reuses session" 1 "$(grep -oE -- '--session-id [^ ]+' "$B/pi-calls" | sort -u | wc -l | tr -d ' ')"
check "two pi calls" 2 "$(wc -l < "$B/pi-calls" | tr -d ' ')"
check "turn count" 2 "$(tj r2 | jq -r .turns)"
check "turn 2 prompt" yes "$(truthy grep -q 'This is turn 2' "$B/last-pi-args")"
check "show default = last turn" yes "$(truthy grep -q 'Pi worker: r2' <<<"$("$PW" show r2)")"
check "show --all headers" 2 "$("$PW" show r2 --all | grep -c '^===== turn ')"
"$PW" show r2 --turn 3 >/dev/null 2>&1; check "show missing turn exits 65" 65 "$?"
"$PW" send nobody --message x >/dev/null 2>&1; check "send unknown teammate exits 65" 65 "$?"
"$PW" send r2 >/dev/null 2>&1; check "send without message exits 64" 64 "$?"
mode questions
"$PW" send r2 --message "q3" >/dev/null 2>&1; check "questions turn exit 0" 0 "$?"
check "questions surfaced in summary" yes "$(truthy grep -q 'Which file should change' <<<"$("$PW" show r2)")"
mode research_modify
"$PW" send r2 --message "q4" >/dev/null 2>&1; check "read-role change on later turn exits 3" 3 "$?"
"$PW" clean r2 --force >/dev/null 2>&1

mode success
"$PW" spawn i2 --task "$TT" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
gitc -C "$PI_PILOT_HOME/worktrees/app/i2" add -A && gitc -C "$PI_PILOT_HOME/worktrees/app/i2" commit -qm "orchestrator commit"
mode success_nochanges
"$PW" send i2 --message "fix" >/dev/null 2>&1; check "orchestrator commit between turns ok" 0 "$?"
check "no commit violation reported" no "$(truthy grep -q 'contract violation: workers must not commit' <<<"$("$PW" show i2)")"
check "status shows role and turns" yes "$(truthy grep -qE 'i2 +implementer +2 ' <<<"$("$PW" status)")"
"$PW" clean i2 --force >/dev/null 2>&1

mode sleep
"$PW" spawn b1 --role researcher --message wait >/dev/null 2>&1 &
bp=$!
i=0; while [ $i -lt 100 ] && ! "$PW" status 2>/dev/null | grep -qE 'b1 .* running'; do sleep 0.1; i=$((i + 1)); done
"$PW" send b1 --message more >/dev/null 2>"$WORK/busy.err"; check "send while busy exits 65" 65 "$?"
check "busy message" yes "$(truthy grep -q busy "$WORK/busy.err")"
"$PW" clean b1 --force >/dev/null 2>&1; wait "$bp" 2>/dev/null
mode success_nochanges

if command -v tmux >/dev/null 2>&1; then
  echo "== teammates: tmux turns"
  mode success_nochanges
  "$PW" spawn tm1 --role researcher --message one --tmux >/dev/null 2>&1; "$PW" wait tm1 >/dev/null 2>&1
  check "tmux turn 1 exit" 0 "$?"
  "$PW" send tm1 --message two --tmux >/dev/null 2>&1; "$PW" wait tm1 >/dev/null 2>&1
  check "tmux turn 2 exit" 0 "$?"
  check "tmux window per turn" 2 "$(tmux list-windows -t "=pi-app-tm1" 2>/dev/null | wc -l | tr -d ' ')"
  "$PW" clean tm1 --force >/dev/null 2>&1
fi

echo "== teammates: failed turn launch keeps the teammate"
mode success_nochanges
"$PW" spawn keep1 --role researcher --message one >/dev/null 2>&1
TSTUB="$WORK/tmuxfail"; mkdir -p "$TSTUB"
printf '#!/bin/sh\ncase "$1" in has-session) exit 1 ;; *) exit 1 ;; esac\n' > "$TSTUB/tmux"; chmod +x "$TSTUB/tmux"
( PATH="$TSTUB:$PATH"; "$PW" send keep1 --message two --tmux >/dev/null 2>&1 ); check "failed tmux send exits 65" 65 "$?"
check "failed send keeps worktree" yes "$(truthy test -d "$PI_PILOT_HOME/worktrees/app/keep1")"
check "failed send keeps branch" yes "$(truthy git -C "$WORK/repos/app" rev-parse --verify -q agent/keep1)"
check "failed send keeps turn count" 1 "$(jq -r .turns "$PI_PILOT_HOME/teams/app/keep1/teammate.json")"
"$PW" send keep1 --message three >/dev/null 2>&1; check "send works after failed launch" 0 "$?"
check "turn count after recovery" 2 "$(jq -r .turns "$PI_PILOT_HOME/teams/app/keep1/teammate.json")"
"$PW" clean keep1 --force >/dev/null 2>&1

echo "== models integration"
# Start with a clean provider state so the fixture-driven catalog is rebuilt here,
# not with any live models.dev.json cache left by earlier launcher tests.
rm -rf "$PI_PILOT_HOME/state" "$PI_PILOT_HOME/models.conf"
export PI_PILOT_MODELS_DEV_URL="file://$REPO_DIR/tests/fixtures/models.dev.json"
cat > "$B/models.txt" <<'EOF'
opencode-go     glm-5.3-flash                1M       128K     yes       no
opencode-go     kimi-k2.7-code               256K     64K      yes       no
opencode-go     kimi-k3                      1M       1M       yes       no
github-copilot  kimi-k3                      1M       1M       yes       no
github-copilot  gpt-5.3-codex                128K     32K      yes       no
opencode        beam-free                    128K     32K      yes       no
opencode        claude-opus-5-5              200K     64K      yes       no
ollama          llama4                       128K     32K      yes       no
EOF
echo ready > "$B/auth-opencode-go"
echo ready > "$B/auth-github-copilot"
echo ready > "$B/auth-opencode"
mkdir -p "$PI_CODING_AGENT_DIR"
cat > "$PI_CODING_AGENT_DIR/models.json" <<'EOF'
{
  "providers": {
    "ollama": {
      "baseUrl": "http://localhost:11434/v1"
    }
  }
}
EOF
cd "$WORK/repos/app" || exit 1
mode success_nochanges

out=$("$PW" spawn m1 --role researcher --message "test" 2>&1); code=$?
check "default model for researcher" 0 "$code"
check "default model picks opencode-go/glm-5.3-flash" yes "$(truthy grep -qF -- '--model opencode-go/glm-5.3-flash' "$B/last-pi-args")"
check "default model info line" yes "$(truthy grep -q 'model:' <<<"$out")"
"$PW" clean m1 --force >/dev/null 2>&1

out=$("$PW" models approve opencode/beam-free 2>&1); code=$?
check "models approve without flag exits 65" 65 "$code"
check "models approve prints risks" yes "$(truthy grep -q 'routed through third parties' <<<"$out")"

out=$("$PW" spawn m2 --role researcher --message "test" --model opencode/beam-free 2>&1); code=$?
check "unapproved free model rejected" 65 "$code"
check "unapproved free model mentions approve" yes "$(truthy grep -q 'approve' <<<"$out")"

mode success
out=$("$PW" spawn m3 --role researcher --message "test" --model opencode/claude-opus-5-5 2>&1); code=$?
check "unrated model warns but runs" 0 "$code"
check "unrated model warning" yes "$(truthy grep -q 'not rated' <<<"$out")"
"$PW" clean m3 --force >/dev/null 2>&1

echo "== ZDR with providers"
mkrepo "$WORK/repos/zdr-provider"
cd "$WORK/repos/zdr-provider" || exit 1
git remote add origin git@github.com:example/Acme-Vault.git
mode success_nochanges
"$PW" models set budget github-copilot none >/dev/null 2>&1
out=$(PI_PILOT_ZDR_MODELS="github-copilot/kimi-k3" "$PW" spawn z1 --role researcher --message "test" --model github-copilot/kimi-k3 2>&1); code=$?
check "ZDR explicit provider/model allowed" 0 "$code"
"$PW" clean z1 --force >/dev/null 2>&1

out=$(PI_PILOT_ZDR_MODELS="github-copilot/kimi-k3" "$PW" spawn z2 --role researcher --message "test" --model opencode-go/kimi-k3 2>&1); code=$?
check "ZDR opencode-go model not on list rejected" 65 "$code"

# Fake curl for local server checks: no test may depend on a real server.
mkdir -p "$WORK/curlbin"
cat > "$WORK/curlbin/curl" <<'EOF'
#!/bin/sh
case "$*" in
  *up.test*|*localhost:11434*) printf 0.001; exit 0 ;;
  *slow.test*) printf 0.002; exit 28 ;;
  *) printf 0.000000; exit 7 ;;
esac
EOF
chmod +x "$WORK/curlbin/curl"
out=$(PATH="$WORK/curlbin:$PATH" PI_PILOT_ZDR_MODELS="github-copilot/kimi-k3" "$PW" spawn z3 --role researcher --message "test" --model ollama/llama4 2>&1); code=$?
check "ZDR local model allowed" 0 "$code"
"$PW" clean z3 --force >/dev/null 2>&1

cd "$WORK/repos/app" || exit 1

echo "== spawn go-usage 5h warning"
# Plant a fixture cache and bind opencode-go to the go-usage budget.
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":85,"resetsAt":"2026-11-25T14:00:00Z"},"weekly":{"status":"ok","percent":20,"resetsAt":"2026-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2026-11-30T20:09:27.000Z"}}}
EOF
"$PW" models set budget opencode-go go-usage >/dev/null 2>&1
mode success
out=$("$PW" spawn g1 --role researcher --message "test" 2>&1); code=$?
check "spawn go-usage 5h warning exit 0" 0 "$code"
check "spawn go-usage 5h warning printed" yes "$(truthy grep -q '5h window at 85%' <<<"$out")"
check "spawn go-usage warning mentions resets time" yes "$(truthy grep -q 'resets 2026-11-25 14:00 UTC' <<<"$out")"
check "spawn go-usage warning mentions spend" yes "$(truthy grep -q 'this run spends from it' <<<"$out")"
"$PW" clean g1 --force >/dev/null 2>&1

# Lower 5h usage: no warning.
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":50,"resetsAt":"2026-11-25T14:00:00.000Z"},"weekly":{"status":"ok","percent":90,"resetsAt":"2026-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":95,"resetsAt":"2026-11-30T20:09:27.000Z"}}}
EOF
out=$("$PW" spawn g2 --role researcher --message "test" 2>&1); code=$?
check "spawn go-usage 50% no 5h warning exit 0" 0 "$code"
check "spawn go-usage 50% no 5h warning" no "$(truthy grep -q '5h window' <<<"$out")"
"$PW" clean g2 --force >/dev/null 2>&1

echo "== spawn go-usage malformed percent"
# Simulate a usage endpoint returning a non-numeric 5h percentage by overriding
# go_usage_windows in a temporary repo clone.
rm -rf "$WORK/mockrepo"; mkdir -p "$WORK/mockrepo/lib"
cp "$REPO_DIR/VERSION" "$WORK/mockrepo/"
cp -R "$REPO_DIR/roles" "$WORK/mockrepo/"
cp "$REPO_DIR/lib/pi-pilot-models.sh" "$WORK/mockrepo/lib/pi-pilot-models.sh"
cp "$REPO_DIR/lib/pi-pilot-ratings.sh" "$WORK/mockrepo/lib/pi-pilot-ratings.sh"
cat >> "$WORK/mockrepo/lib/pi-pilot-models.sh" <<'EOF'

go_usage_windows() {
  printf '5h bad 2026-11-25T14:00:00Z\n'
}
EOF
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":85,"resetsAt":"2026-11-25T14:00:00Z"},"weekly":{"status":"ok","percent":20,"resetsAt":"2026-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2026-11-30T20:09:27.000Z"}}}
EOF
"$PW" models set budget opencode-go go-usage >/dev/null 2>&1
mode success
out=$(PI_PILOT_REPO_DIR="$WORK/mockrepo" "$PW" spawn malformed --role researcher --message "test" 2>&1); code=$?
check "spawn go-usage malformed pct exit 0" 0 "$code"
check "spawn go-usage malformed pct no integer error" no "$(truthy grep -q 'integer.*expected' <<<"$out")"
check "spawn go-usage malformed pct no 5h warning" no "$(truthy grep -q '5h window' <<<"$out")"
"$PW" clean malformed --force >/dev/null 2>&1

echo "== quota detection and failover"
# Run the plain 429 test first, before opencode-go is marked exhausted.
mode ratelimit429
out=$("$PW" spawn q2 --role researcher --message "test" 2>&1); code=$?
check "ratelimit429 exit 3" 3 "$code"
sum=$(echo "$PI_PILOT_HOME/logs/app/q2-"*.summary.md)
check "ratelimit429 summary lacks Provider exhausted" no "$(truthy grep -q 'Provider exhausted' "$sum")"
"$PW" clean q2 --force >/dev/null 2>&1

mode quota402
out=$("$PW" spawn q1 --role researcher --message "test" 2>&1); code=$?
check "quota402 exit 3" 3 "$code"
sum=$(echo "$PI_PILOT_HOME/logs/app/q1-"*.summary.md)
check "quota402 summary mentions Provider exhausted" yes "$(truthy grep -q 'Provider exhausted: opencode-go' "$sum")"
check "quota402 providers.json records opencode-go" yes "$(truthy grep -q '"opencode-go"' "$PI_PILOT_HOME/state/providers.json")"
"$PW" clean q1 --force >/dev/null 2>&1

# After the 402 above, opencode-go is exhausted. github-copilot/kimi-k3 is made
# non-free by the budget none rule, so it qualifies as a family/canonical failover
# pick for the normal tier. Use the implementer role (normal tier) so a real
# failover exists; the researcher tier (mechanical) has no equivalent outside
# opencode-go and would exit 65.
mode success_nochanges
out=$("$PW" spawn q3 --role implementer --message "test" 2>&1); code=$?
check "after 402 failover exits 0" 0 "$code"
check "after 402 failover picks non-opencode-go" yes "$(truthy grep -qvF -- '--model opencode-go/' "$B/last-pi-args")"
"$PW" clean q3 --force >/dev/null 2>&1

echo "== quota false positives"
mkdir -p "$WORK/custompi"
cat > "$WORK/custompi/pi" <<EOF
#!/bin/bash
MAIN_PI="$B/pi"
if [ "\$1" = auth ] || [ "\$1" = --list-models ]; then
  exec "\$MAIN_PI" "\$@"
fi
mode=\$(cat "$B/mode" 2>/dev/null || echo success)
echo "session-20261124-204021-xyz" >&2
printf '%s\n' '{"type":"session","id":"x"}'
printf '%s\n' '{"type":"agent_start"}'
case "\$mode" in
  nonquota)
    printf '%s\n' '{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"something went wrong","content":[]}}' ;;
  num402)
    printf '%s\n' '{"type":"message_end","message":{"role":"assistant","stopReason":"error","errorMessage":"error 14025 tokens","content":[]}}' ;;
esac
printf '%s\n' '{"type":"agent_settled"}'
exit 0
EOF
chmod +x "$WORK/custompi/pi"

# Start with no exhausted-provider state so the default model can be chosen.
rm -f "$PI_PILOT_HOME/state/providers.json"
mode nonquota
out=$(PATH="$WORK/custompi:$PATH" "$PW" spawn fp1 --role researcher --message "test" 2>&1); code=$?
check "non-quota failure with timestamped stderr exits 3" 3 "$code"
check "no providers.json for non-quota failure" no "$(truthy test -f "$PI_PILOT_HOME/state/providers.json")"
"$PW" clean fp1 --force >/dev/null 2>&1

rm -f "$PI_PILOT_HOME/state/providers.json"
mode num402
out=$(PATH="$WORK/custompi:$PATH" "$PW" spawn fp2 --role researcher --message "test" 2>&1); code=$?
check "number 14025 not treated as 402" 3 "$code"
check "no providers.json for 14025 error" no "$(truthy test -f "$PI_PILOT_HOME/state/providers.json")"
"$PW" clean fp2 --force >/dev/null 2>&1

echo "== ended-subscription 403 is exhausted, unrelated 403 is not"
# An ended OpenCode Go subscription (HTTP 403) must mark the provider exhausted,
# exactly like a 402. Use the default fake pi (tests/fake-pi) with its new modes.
rm -f "$PI_PILOT_HOME/state/providers.json"
mode subended403
out=$("$PW" spawn s1 --role researcher --message "test" 2>&1); code=$?
check "subended403 exit 3" 3 "$code"
sum=$(echo "$PI_PILOT_HOME/logs/app/s1-"*.summary.md)
check "subended403 summary mentions Provider exhausted: opencode-go" yes "$(truthy grep -q 'Provider exhausted: opencode-go' "$sum")"
check "subended403 providers.json records opencode-go" yes "$(truthy grep -q '"opencode-go"' "$PI_PILOT_HOME/state/providers.json")"
"$PW" clean s1 --force >/dev/null 2>&1

rm -f "$PI_PILOT_HOME/state/providers.json"
mode denied403
out=$("$PW" spawn d1 --role researcher --message "test" 2>&1); code=$?
check "denied403 exit 3" 3 "$code"
check "denied403 creates no providers.json" no "$(truthy test -f "$PI_PILOT_HOME/state/providers.json")"
"$PW" clean d1 --force >/dev/null 2>&1

echo "== usage --provider"
out=$("$PW" usage --provider opencode-go 2>&1); code=$?
check "usage --provider opencode-go exit 0" 0 "$code"

echo "== hook budget notice"
mkdir -p "$PI_PILOT_HOME/logs/app"
cat > "$PI_PILOT_HOME/logs/app/b1-20261124-120000.summary.md" <<'EOF'
# Pi worker: b1
- Model: opencode-go/kimi-k2.7-code
- Exit code: 0
- Tokens: in 1000000, out 0
- Cost (USD): 0
EOF
cat > "$PI_PILOT_HOME/logs/app/b2-20261124-130000.summary.md" <<'EOF'
# Pi worker: b2
- Model: opencode-go/kimi-k2.7-code
- Exit code: 0
- Tokens: in 1000000, out 0
- Cost (USD): 0
EOF
"$PW" models set budget opencode-go 0.0001/day >/dev/null 2>&1
rm -f "$PI_PILOT_HOME/state/notice-budget-opencode-go"
out=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1)
check "hook budget notice exit 0" 0 "$?"
check "hook budget notice contains at" yes "$(truthy grep -q 'at ' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"
check "hook budget notice contains % of its" yes "$(truthy grep -q '% of its' <<<"$(jq -r .hookSpecificOutput.additionalContext <<<"$out")")"

echo "== hook go-usage notices"
rm -f "$PI_PILOT_HOME/state/notice-budget-opencode-go"*
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":85,"resetsAt":"2026-11-25T14:00:00Z"},"weekly":{"status":"ok","percent":20,"resetsAt":"2026-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2026-11-30T20:09:27.000Z"}}}
EOF
"$PW" models set budget opencode-go go-usage >/dev/null 2>&1
out=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1); code=$?
check "hook go-usage exit 0" 0 "$code"
ctx=$(jq -r .hookSpecificOutput.additionalContext <<<"$out" 2>/dev/null)
check "hook go-usage 5h notice mentions window" yes "$(truthy grep -q 'opencode-go 5h window at 85%' <<<"$ctx")"
check "hook go-usage 5h notice mentions reset" yes "$(truthy grep -q 'resets 2026-11-25 14:00 UTC' <<<"$ctx")"
# Old code reported the binding (highest) window, so a month at 50% would be silent.
check "hook go-usage old code would not warn" no "$(truthy grep -q 'month window at 50%' <<<"$ctx")"
bad=$(find "$PI_PILOT_HOME/state" -maxdepth 1 -name 'notice-budget-opencode-go*' -name '*:*' 2>/dev/null)
check "hook go-usage notice state file has no colon" no "$(truthy test -n "$bad")"
check "hook go-usage notice state file sanitized" yes "$(truthy test -f "$PI_PILOT_HOME/state/notice-budget-opencode-go-5h-2026-11-25T14-00-00Z")"

# Same resetsAt: suppressed by daily_notice.
out2=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1)
ctx2=$(jq -r .hookSpecificOutput.additionalContext <<<"$out2" 2>/dev/null)
check "hook go-usage same resetsAt once" no "$(truthy grep -q '5h window at 85%' <<<"$ctx2")"

# New resetsAt for the 5h window: warn again the same day.
rm -f "$PI_PILOT_HOME/state/notice-budget-opencode-go-5h"*
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":85,"resetsAt":"2026-11-25T09:00:00.000Z"},"weekly":{"status":"ok","percent":20,"resetsAt":"2026-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2026-11-30T20:09:27.000Z"}}}
EOF
out3=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1)
ctx3=$(jq -r .hookSpecificOutput.additionalContext <<<"$out3" 2>/dev/null)
check "hook go-usage new resetsAt warns again" yes "$(truthy grep -q '5h window at 85%' <<<"$ctx3")"

# Both 5h and week cross the threshold: two notices, 5h first.
rm -f "$PI_PILOT_HOME/state/notice-budget-opencode-go"*
cat > "$PI_PILOT_HOME/state/go-usage.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":85,"resetsAt":"2026-11-25T05:27:44.000Z"},"weekly":{"status":"ok","percent":90,"resetsAt":"2026-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":50,"resetsAt":"2026-11-30T20:09:27.000Z"}}}
EOF
out4=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1)
ctx4=$(jq -r .hookSpecificOutput.additionalContext <<<"$out4" 2>/dev/null)
check "hook go-usage 5h mentioned" yes "$(truthy grep -q '5h window at 85%' <<<"$ctx4")"
check "hook go-usage week mentioned" yes "$(truthy grep -q 'week window at 90%' <<<"$ctx4")"
check "hook go-usage 5h notice first" yes "$(truthy sh -c 'printf "%s" "$1" | tr "\n" " " | grep -q "5h window at 85%.*week window at 90%"' _ "$ctx4")"

echo "== compare and verdict"
# Earlier sections replace models.txt, mark providers exhausted and change auth; start clean.
rm -rf "$PI_PILOT_HOME/state" "$PI_PILOT_HOME/models.conf"
rm -f "$B"/mode-* "$B"/auth-opencode-go
cat > "$B/models.txt" <<'EOF'
opencode-go     glm-5.3-flash                1M       128K     yes       no
opencode-go     kimi-k2.7-code               256K     64K      yes       no
opencode-go     kimi-k3                      1M       1M       yes       no
EOF
mode success
# Earlier sections committed the same hello.txt; remove it so contestant A has a diff.
git -C "$WORK/repos/app" rm -q --ignore-unmatch hello.txt && gitc -C "$WORK/repos/app" commit -q --allow-empty -m "compare fixture"
GM=opencode-go/glm-5.3-flash; KM=opencode-go/kimi-k2.7-code; JM=opencode-go/kimi-k3
printf '# Task: add hello\n\nCreate hello.txt.\n' > "$WORK/cmp-task.md"
echo success_nochanges > "$B/mode-opencode-go_kimi-k2.7-code"
out=$("$PW" compare cg --role implementer --task "$WORK/cmp-task.md" --models "$GM,$KM" 2>&1); code=$?
check "compare exit 0" 0 "$code"
G="$PI_PILOT_HOME/groups/app/cg"
check "compare letters" "A B" "$(jq -r '[.contestants[].letter] | join(" ")' "$G/group.json")"
check "compare models order" "$GM $KM" "$(jq -r '[.contestants[].model] | join(" ")' "$G/group.json")"
check "compare teammates" yes "$( [ -d "$PI_PILOT_HOME/worktrees/app/cg-a" ] && [ -d "$PI_PILOT_HOME/worktrees/app/cg-b" ] && echo yes || echo no)"
check "compare cost recorded" 0.0001 "$(jq -r '.contestants[0].cost' "$G/group.json")"
check "compare no judge" null "$(jq -c .judge_opinion "$G/group.json")"
check "compare bundle blind" no "$(grep -q -e glm-5.3-flash -e kimi-k2.7-code -e opencode-go "$G/bundle.md" && echo yes || echo no)"
check "compare bundle A diff" yes "$(grep -q 'hello.txt' "$G/bundle.md" && echo yes || echo no)"
check "compare bundle sections" 2 "$(grep -c '^## Contestant ' "$G/bundle.md")"
check "summary has role" yes "$(grep -q '^- Role: implementer$' "$(logs)/cg-a-$(cat "$(logs)/cg-a.latest").summary.md" && echo yes || echo no)"
"$PW" compare cg --role implementer --task "$WORK/cmp-task.md" --models "$GM,$KM" >/dev/null 2>&1; check "compare duplicate group" 65 "$?"
"$PW" compare c1 --role implementer --task "$WORK/cmp-task.md" --models "$GM" >/dev/null 2>&1; check "compare one model" 64 "$?"
"$PW" compare c5 --role implementer --task "$WORK/cmp-task.md" --models "$GM,$KM,$JM,a/b,c/d" >/dev/null 2>&1; check "compare five models" 64 "$?"
"$PW" compare cd --role implementer --task "$WORK/cmp-task.md" --models "$GM,$GM" >/dev/null 2>&1; check "compare duplicate model" 64 "$?"
"$PW" compare cm --role implementer --task "$WORK/cmp-task.md" --models "$GM,opencode-go/muse-spark-x" >/dev/null 2>&1; check "compare muse spark" 65 "$?"
check "compare refusal leaves no group" no "$( [ -e "$PI_PILOT_HOME/groups/app/cm/group.json" ] && echo yes || echo no)"

echo exit7 > "$B/mode-opencode-go_glm-5.3-flash"
"$PW" compare ce1 --role implementer --task "$WORK/cmp-task.md" --models "$GM,$KM" >/dev/null 2>&1; check "compare one failure -> 0" 0 "$?"
echo length > "$B/mode-opencode-go_kimi-k2.7-code"
"$PW" compare ce2 --role implementer --task "$WORK/cmp-task.md" --models "$GM,$KM" >/dev/null 2>&1; check "compare all fail -> first code" 7 "$?"
rm -f "$B"/mode-*

printf 'Both work.\n\n```verdict\nranking: B, A\nscores: A correctness=3 completeness=3 scope=5 quality=3; B correctness=5 completeness=4 scope=5 quality=4\nrationale: B is cleaner (hello.txt:1).\n```\n' > "$B/judge-text"
echo judge > "$B/mode-opencode-go_kimi-k3"
out=$("$PW" compare cj --role implementer --message "add hello" --models "$GM,$KM" --judge "$JM" 2>&1); code=$?
G="$PI_PILOT_HOME/groups/app/cj"
check "judge compare exit" 0 "$code"
check "judge ranking parsed" '[["B"],["A"]]' "$(jq -c .judge_opinion.ranking "$G/group.json")"
check "judge rationale" "B is cleaner (hello.txt:1)." "$(jq -r .judge_opinion.rationale "$G/group.json")"
check "judge recorded" "cj-judge $JM" "$(jq -r '"\(.judge.name) \(.judge.model)"' "$G/group.json")"
check "judge family warning" yes "$(printf '%s' "$out" | grep -q 'same model family (kimi)' && echo yes || echo no)"
check "judge task has bundle" yes "$(grep -q '^## Contestant A' "$G/judge-task.md" && echo yes || echo no)"
check "judge task blind" no "$(grep -q -e glm-5.3-flash -e kimi-k2.7-code "$G/judge-task.md" && echo yes || echo no)"
printf 'No block here.\n' > "$B/judge-text"
"$PW" compare cj2 --role implementer --message "add hello" --models "$GM,$KM" --judge "$JM" >/dev/null 2>&1
check "judge missing block" "no fenced verdict block in the judge response" "$(jq -r .judge_opinion.error "$PI_PILOT_HOME/groups/app/cj2/group.json")"
printf '```verdict\nranking: B, Z\n```\n' > "$B/judge-text"
"$PW" compare cj3 --role implementer --message "add hello" --models "$GM,$KM" --judge "$JM" >/dev/null 2>&1; check "judge malformed not fatal" 0 "$?"
check "judge malformed block" yes "$(jq -r .judge_opinion.error "$PI_PILOT_HOME/groups/app/cj3/group.json" | grep -q 'every contestant' && echo yes || echo no)"
rm -f "$B"/mode-* "$B/judge-text"

"$PW" verdict cj --ranking "B, A" --tag tests >/dev/null 2>&1; check "verdict cli rc" 0 "$?"
check "verdict cli line" "compare cj true" "$(tail -n1 "$PI_PILOT_HOME/ratings/verdicts.jsonl" | jq -r '"\(.kind) \(.group) \(.judge_agreed)"')"
"$PW" verdict cg-a --outcome accepted >/dev/null 2>&1; check "verdict single cli rc" 0 "$?"
check "verdict single cli line" "single implementer $GM" "$(tail -n1 "$PI_PILOT_HOME/ratings/verdicts.jsonl" | jq -r '"\(.kind) \(.role) \(.model)"')"
printf 'a model x lm1-fast lm1 loc/lm1\n' > "$WORK/redact.txt"
bash -c '. "$1/lib/pi-pilot-compare.sh"; _redact "$2" loc/lm1 loc/model loc/lm1-fast' _ "$REPO_DIR" "$WORK/redact.txt"
check "compare redact ids" "a [model] x [model] [model] [model]" "$(cat "$WORK/redact.txt")"
printf 'KIMI-K3 by Opencode-Go/Kimi-K3\n' > "$WORK/redact2.txt"
bash -c '. "$1/lib/pi-pilot-compare.sh"; _redact "$2" opencode-go/kimi-k3' _ "$REPO_DIR" "$WORK/redact2.txt"
check "compare redact ignores case" "[model] by [model]" "$(cat "$WORK/redact2.txt")"
printf '  ```verdict\r\n  ranking: B, A\r\n  scores: A=1\r\n  rationale: fine\r\n  ```\r\n' > "$WORK/judge-crlf.txt"
check "compare judge crlf and indent" '{"ranking":[["B"],["A"]],"scores":"A=1","rationale":"fine"}' \
  "$(bash -c '. "$1/lib/pi-pilot-ratings.sh"; . "$1/lib/pi-pilot-compare.sh"; _parse_judge "$2" "A B"' _ "$REPO_DIR" "$WORK/judge-crlf.txt")"
cbase=$(gitc -C "$WORK/repos/app" rev-parse HEAD); gitc -C "$WORK/repos/app" worktree add -q --detach "$WORK/cdff" HEAD
( cd "$WORK/cdff" && echo one > done.txt && git add done.txt && git -c user.name=t -c user.email=t@example.com commit -qm c && echo two > "año b.txt" )
cdiff=$(bash -c '. "$1/lib/pi-pilot-compare.sh"; _contestant_diff "$2" full "$3"' _ "$REPO_DIR" "$WORK/cdff" "$cbase")
check "compare diff includes commits" yes "$(printf '%s' "$cdiff" | grep -q '^+one' && echo yes || echo no)"
check "compare diff includes non-ascii names" yes "$(printf '%s' "$cdiff" | grep -q '^+two' && echo yes || echo no)"
gitc -C "$WORK/repos/app" worktree remove --force "$WORK/cdff"
printf 'loc             lm1                          128K     32K      yes       no\nloc             lm2                          128K     32K      yes       no\n' >> "$B/models.txt"
rm -rf "$PI_PILOT_HOME/state"; "$PW" models set local loc on >/dev/null 2>&1
echo slow > "$B/mode-loc_lm1"; echo slow > "$B/mode-loc_lm2"; rm -f "$B/trace"
"$PW" compare cl --role implementer --message "hi" --models "loc/lm1,loc/lm2" >/dev/null 2>&1; check "compare local rc" 0 "$?"
check "compare local runs one at a time" "start loc/lm1,end loc/lm1,start loc/lm2,end loc/lm2" "$(paste -sd, "$B/trace")"
# An interrupted compare stops every model it started, and the group can be run again.
echo hang > "$B/mode-opencode-go_glm-5.3-flash"; echo hang > "$B/mode-loc_lm1"
for s in TERM INT; do
  perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' "$PW" compare "ci$s" --role implementer --message "hi" \
    --models "opencode-go/glm-5.3-flash,loc/lm1" >/dev/null 2>"$WORK/ci.err" &
  cpid=$!; i=0
  while [ $i -lt 100 ] && [ -z "$(sed -n 2p "$PI_PILOT_HOME/logs/app/ci$s-b.pid" 2>/dev/null)" ]; do sleep 0.1; i=$((i + 1)); done
  p1=$(sed -n 2p "$PI_PILOT_HOME/logs/app/ci$s-a.pid" 2>/dev/null); p2=$(sed -n 2p "$PI_PILOT_HOME/logs/app/ci$s-b.pid" 2>/dev/null)
  check "compare $s both models were running" yes "$(kill -0 "$p1" 2>/dev/null && kill -0 "$p2" 2>/dev/null && echo yes || echo no)"
  kill -"$s" "$cpid"; wait "$cpid"; code=$?
  [ "$s" = TERM ] && want=143 || want=130
  check "compare $s exit code" "$want" "$code"
  check "compare $s stops both models" no "$( { kill -0 "$p1" || kill -0 "$p2"; } 2>/dev/null && echo yes || echo no)"
  check "compare $s says how to clean" yes "$(grep -q "clean ci$s-a" "$WORK/ci.err" && echo yes || echo no)"
  "$PW" clean "ci$s-a" --force >/dev/null 2>&1; "$PW" clean "ci$s-b" --force >/dev/null 2>&1
done
echo success > "$B/mode-opencode-go_glm-5.3-flash"; echo success > "$B/mode-loc_lm1"; echo hang > "$B/mode-opencode-go_kimi-k3"
"$PW" compare cij --role implementer --message "hi" --models "opencode-go/glm-5.3-flash,loc/lm1" --judge opencode-go/kimi-k3 >/dev/null 2>"$WORK/cij.err" &
cpid=$!; i=0
while [ $i -lt 200 ] && [ -z "$(sed -n 2p "$PI_PILOT_HOME/logs/app/cij-judge.pid" 2>/dev/null)" ]; do sleep 0.1; i=$((i + 1)); done
p1=$(sed -n 2p "$PI_PILOT_HOME/logs/app/cij-judge.pid" 2>/dev/null)
check "compare judge was running" yes "$(kill -0 "$p1" 2>/dev/null && echo yes || echo no)"
kill -TERM "$cpid"; wait "$cpid"; check "compare interrupted judge exit code" 143 "$?"
check "compare stops the judge" no "$(kill -0 "$p1" 2>/dev/null && echo yes || echo no)"
check "compare interrupted judge points to verdict" yes "$(grep -q 'verdict cij --ranking' "$WORK/cij.err" && echo yes || echo no)"
for w in cij-a cij-b cij-judge; do "$PW" clean "$w" --force >/dev/null 2>&1; done
"$PW" compare ciINT --role implementer --message "hi" --models "opencode-go/glm-5.3-flash,loc/lm1" >/dev/null 2>&1
check "compare can be run again after an interrupt" 0 "$?"
"$PW" clean ciINT-a --force >/dev/null 2>&1; "$PW" clean ciINT-b --force >/dev/null 2>&1
for w in cl-a cl-b; do "$PW" clean "$w" --force >/dev/null 2>&1; done
rm -f "$B"/mode-* "$B/trace" "$PI_PILOT_HOME/models.conf"; rm -rf "$PI_PILOT_HOME/state"
for w in cg-a cg-b cj-a cj-b cj-judge cj2-a cj2-b cj2-judge cj3-a cj3-b cj3-judge ce1-a ce1-b ce2-a ce2-b; do "$PW" clean "$w" --force >/dev/null 2>&1; done
echo "== hook does not rebuild catalog"
rm -rf "$PI_PILOT_HOME/state" "$PI_PILOT_HOME/models.conf"
: > "$B/pi-calls"
out=$(PI_PILOT_AUTO_UPDATE=0 "$PW" hook session-start </dev/null 2>&1); code=$?
check "hook no catalog exit 0" 0 "$code"
check "hook no catalog makes no pi calls" 0 "$(wc -l < "$B/pi-calls" | tr -d ' ')"
check "hook no catalog output valid or empty" yes "$( [ -z "$out" ] || jq -e . <<<"$out" >/dev/null 2>&1 && echo yes || echo no)"

echo "== spawn uses suggest"
rm -rf "$PI_PILOT_HOME/state"; rm -f "$B"/mode-* "$B"/auth-opencode-go
mode success
cat > "$PI_PILOT_HOME/models.conf" <<'EOF'
tier      opencode-go/glm-5.3-flash      normal
tier      opencode-go/kimi-k2.7-code     normal
tier      opencode-go/kimi-k3            normal
block     */muse-spark-*
failover  normal   auto
EOF
rm -f "$PI_PILOT_HOME/state/catalog.tsv"
SV="$PI_PILOT_HOME/ratings/verdicts.jsonl"; mkdir -p "$PI_PILOT_HOME/ratings"; cp "$SV" "$WORK/verdicts.bak" 2>/dev/null; : > "$SV"
out=$("$PW" spawn sg0 --role implementer --message "hi" 2>&1)
check "spawn no ratings uses tier default" opencode-go/glm-5.3-flash "$(jq -r .model "$PI_PILOT_HOME/teams/app/sg0/teammate.json")"
check "spawn no ratings no suggest note" no "$(printf '%s' "$out" | grep -q 'suggest:' && echo yes || echo no)"
i=0; while [ $i -lt 5 ]; do i=$((i + 1))
  printf '{"id":"app/sp%s#1","repo":"app","kind":"compare","role":"implementer","group":"sp%s","ranking":[["opencode-go/kimi-k3"],["opencode-go/kimi-k2.7-code"],["opencode-go/glm-5.3-flash"]]}\n' $i $i >> "$SV"
done
out=$("$PW" spawn sg1 --role implementer --message "hi" 2>&1)
check "spawn qualified uses suggest" opencode-go/kimi-k3 "$(jq -r .model "$PI_PILOT_HOME/teams/app/sg1/teammate.json")"
check "spawn says suggest" yes "$(printf '%s' "$out" | grep -q 'model: opencode-go/kimi-k3 (suggest:' && echo yes || echo no)"
out=$("$PW" models suggest implementer 2>&1); check "models suggest cli rc" 0 "$?"
check "models suggest cli pick" "pick: opencode-go/kimi-k3" "$(printf '%s\n' "$out" | head -n 1)"
check "models --role table" yes "$("$PW" models --role implementer 2>/dev/null | awk -F'\t' '$1 == "opencode-go/kimi-k3" && $2 == "normal" { f = 1 } END { exit !f }' && echo yes || echo no)"
mkdir -p "$WORK/oldclone"; echo 0.0.1 > "$WORK/oldclone/VERSION"
[ -f "$PI_PILOT_HOME/install.env" ] && cp "$PI_PILOT_HOME/install.env" "$WORK/install.env.bak"
printf 'REPO_DIR=%s\n' "$WORK/oldclone" > "$PI_PILOT_HOME/install.env"
"$PW" models suggest implementer >/dev/null 2>&1; check "libraries come from the running launcher" 0 "$?"
if [ -f "$WORK/install.env.bak" ]; then mv "$WORK/install.env.bak" "$PI_PILOT_HOME/install.env"; else rm -f "$PI_PILOT_HOME/install.env"; fi
printf 'loc             lm1                          128K     32K      yes       no\n' >> "$B/models.txt"
"$PW" models set local loc on >/dev/null 2>&1; "$PW" models set tier loc/lm1 normal >/dev/null 2>&1
rm -f "$PI_PILOT_HOME/state/catalog.tsv"
"$PW" spawn sg2 --role implementer --message "hi" >/dev/null 2>&1
check "spawn prefers local without games" loc/lm1 "$(jq -r .model "$PI_PILOT_HOME/teams/app/sg2/teammate.json")"
"$PW" models set prefer-local off >/dev/null 2>&1
"$PW" spawn sg3 --role implementer --message "hi" >/dev/null 2>&1
check "spawn prefer-local off uses ratings" opencode-go/kimi-k3 "$(jq -r .model "$PI_PILOT_HOME/teams/app/sg3/teammate.json")"
"$PW" spawn sg4 --role implementer --message "hi" --model opencode-go/glm-5.3-flash >/dev/null 2>&1
check "spawn explicit model wins" opencode-go/glm-5.3-flash "$(jq -r .model "$PI_PILOT_HOME/teams/app/sg4/teammate.json")"
for w in sg2 sg3 sg4; do "$PW" clean "$w" --force >/dev/null 2>&1; done
"$PW" clean sg0 --force >/dev/null 2>&1; "$PW" clean sg1 --force >/dev/null 2>&1
rm -f "$PI_PILOT_HOME/models.conf" "$PI_PILOT_HOME/state/catalog.tsv"
if [ -f "$WORK/verdicts.bak" ]; then mv "$WORK/verdicts.bak" "$SV"; else rm -f "$SV"; fi

echo "== local server down"
rm -rf "$PI_PILOT_HOME/state"; rm -f "$B"/mode-*; mode success
cp "$B/models.txt" "$WORK/models.txt.bak"; cp "$PI_CODING_AGENT_DIR/models.json" "$WORK/models.json.bak" 2>/dev/null
grep -q '^loc  *lm1 ' "$B/models.txt" || printf 'loc             lm1                          128K     32K      yes       no\n' >> "$B/models.txt"
printf 'loc2            lm9                          128K     32K      yes       no\n' >> "$B/models.txt"
ldconf() { # extra policy lines on stdin
  { printf 'tier\topencode-go/glm-5.3-flash\tnormal\ntier\tloc/lm1\tnormal\nlocal\tloc\ton\nblock\t*/muse-spark-*\n'; cat; } > "$PI_PILOT_HOME/models.conf"
  rm -f "$PI_PILOT_HOME/state/catalog.tsv"
}
ldurl() { jq -n --arg a "$1" --arg b "$2" '{providers: {loc: {baseUrl: $a}, loc2: {baseUrl: $b}}}' > "$PI_CODING_AGENT_DIR/models.json"; }
ldmodel() { jq -r .model "$PI_PILOT_HOME/teams/app/$1/teammate.json" 2>/dev/null; }
ldconf </dev/null; ldurl http://127.0.0.1:9/v1 http://127.0.0.1:9/v1
out=$("$PW" spawn ld1 --role implementer --message "hi" 2>&1); check "local down exits 75" 75 "$?"
check "local down names the next option" yes "$(truthy grep -q -- '--model opencode-go/glm-5.3-flash' <<<"$out")"
check "local down creates no branch" no "$(truthy git -C "$WORK/repos/app" rev-parse -q --verify refs/heads/agent/ld1)"
check "local down leaves no task copy" 0 "$(ls "$PI_PILOT_HOME/tasks/app/" | grep -c '^ld1-')"
"$PW" spawn ld2 --role implementer --message "hi" --model loc/lm1 >/dev/null 2>&1; check "explicit local down exits 75" 75 "$?"
"$PW" spawn ld3 --role implementer --message "hi" --model opencode-go/glm-5.3-flash >/dev/null 2>&1; check "chosen option runs" 0 "$?"
ldurl http://up.test/v1 http://up.test/v1
PATH="$WORK/curlbin:$PATH" "$PW" spawn ld4 --role implementer --message "hi" >/dev/null 2>&1; check "local up is used" loc/lm1 "$(ldmodel ld4)"
ldurl http://slow.test/v1 http://slow.test/v1
PATH="$WORK/curlbin:$PATH" "$PW" spawn ld5 --role implementer --message "hi" >/dev/null 2>&1; check "slow local counts as up" loc/lm1 "$(ldmodel ld5)"
ldconf <<<"$(printf 'tier\tloc2/lm9\tnormal\nlocal\tloc2\ton')"; ldurl http://down.test/v1 http://up.test/v1
out=$(PATH="$WORK/curlbin:$PATH" "$PW" spawn ld6 --role implementer --message "hi" 2>&1); check "another local model is used" loc2/lm9 "$(ldmodel ld6)"
check "another local model warns" yes "$(truthy grep -q 'using another local model' <<<"$out")"
ldconf <<<"$(printf 'failover\tnormal\tlocal')"; ldurl http://127.0.0.1:9/v1 http://127.0.0.1:9/v1
out=$("$PW" spawn ld7 --role implementer --message "hi" 2>&1); check "no other model exits 75" 75 "$?"
check "no other model says so" yes "$(truthy grep -q 'no other model is ready' <<<"$out")"
ldconf <<<"$(printf 'prefer-local\tall\toff')"
"$PW" spawn ld8 --role implementer --message "hi" >/dev/null 2>&1; check "prefer-local off ignores the down server" opencode-go/glm-5.3-flash "$(ldmodel ld8)"
for w in ld1 ld2 ld3 ld4 ld5 ld6 ld7 ld8; do "$PW" clean "$w" --force >/dev/null 2>&1; done
mv "$WORK/models.txt.bak" "$B/models.txt"
if [ -f "$WORK/models.json.bak" ]; then mv "$WORK/models.json.bak" "$PI_CODING_AGENT_DIR/models.json"; else rm -f "$PI_CODING_AGENT_DIR/models.json"; fi
rm -f "$PI_PILOT_HOME/models.conf"; rm -rf "$PI_PILOT_HOME/state"

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
