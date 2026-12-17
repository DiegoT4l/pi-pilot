#!/bin/bash
# Library tests for lib/pi-pilot-models.sh. No network, no real ~/.pi.
set -u

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd -P)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/pi-pilot-models-tests.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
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
cp "$REPO_DIR/tests/fake-pi" "$B/pi"
chmod +x "$B/pi"

# Stubs expected by the library.
die() { echo "$*" >&2; exit 65; }
usage_die() { echo "$*" >&2; exit 64; }
info() { :; }
pw_repo_dir() { echo "$REPO_DIR"; }

cat > "$B/models.txt" <<'EOF'
opencode-go     glm-5.3-flash                1M       128K     yes       no
opencode-go     kimi-k2.7-code               256K     64K      yes       no
opencode-go     kimi-k3                      1M       1M       yes       no
opencode-go     muse-spark-x                 128K     32K      yes       no
github-copilot  kimi-k3                      1M       1M       yes       no
github-copilot  gpt-5.3-codex                128K     32K      yes       no
opencode        beam-free                    128K     32K      yes       no
opencode        claude-opus-5-5              200K     64K      yes       no
ollama          llama4                       128K     32K      yes       no
EOF

cat > "$PI_CODING_AGENT_DIR/models.json" <<'EOF'
{
  "providers": {
    "ollama": {
      "baseUrl": "http://localhost:11434/v1"
    }
  }
}
EOF

# All auth ready by default.
echo ready > "$B/auth-opencode-go"
echo ready > "$B/auth-github-copilot"
echo ready > "$B/auth-opencode"
# ollama has no auth file -> fake pi returns ready default

pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; pass=$((pass + 1)); else echo "FAIL $1: expected '$2', got '$3'"; fail=$((fail + 1)); fi; }
truthy() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }

runlib() { ( . "$REPO_DIR/lib/pi-pilot-models.sh"; "$@" ); }

# ---------------------------------------------------------------- catalog
echo "== catalog"
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
out=$(runlib catalog_rows)
pat=$(printf '^opencode-go\tglm-5.3-flash\t')
check "catalog has opencode-go/glm-5.3-flash" yes "$(truthy grep -q "$pat" <<<"$out")"
check "catalog enriches cost_in for glm-5.3-flash" 0.1 "$(grep "$pat" <<<"$out" | cut -f6)"
pat=$(printf '^opencode-go\tkimi-k2.7-code\t')
check "catalog enriches family for kimi-k2.7-code" kimi "$(grep "$pat" <<<"$out" | cut -f11)"
pat=$(printf '^ollama\t')
check "catalog ollama local yes" yes "$(grep "$pat" <<<"$out" | cut -f4 | head -n1)"

# auth-github-copilot file invalid
echo invalid > "$B/auth-github-copilot"
rm -rf "$PI_PILOT_HOME/state"
out=$(runlib catalog_rows)
pat=$(printf '^github-copilot\t')
check "copilot rows auth invalid" invalid "$(grep "$pat" <<<"$out" | cut -f3 | head -n1)"
check "copilot not in failover_order normal" no "$(truthy grep -q "$pat" <<<"$(runlib failover_order normal)")"
echo ready > "$B/auth-github-copilot"

# Env-configured built-in local provider (llama.cpp): `pi auth check` reports
# provider_not_found, but it is local and listed, so it counts as ready.
printf 'llama.cpp       ornith-1.0-9b                64K      64K      yes       no\n' >> "$B/models.txt"
echo not_ready > "$B/auth-llama.cpp"
echo provider_not_found > "$B/auth-reason-llama.cpp"
runlib models_main set local llama.cpp on >/dev/null
rm -rf "$PI_PILOT_HOME/state"
out=$(runlib catalog_rows)
pat=$(printf '^llama[.]cpp\tornith-1.0-9b\t')
check "local provider_not_found counts as ready" ready "$(grep "$pat" <<<"$out" | cut -f3)"
# A remote provider with the same answer stays not ready.
echo not_ready > "$B/auth-opencode"
echo provider_not_found > "$B/auth-reason-opencode"
rm -rf "$PI_PILOT_HOME/state"
out=$(runlib catalog_rows)
pat=$(printf '^opencode\t')
check "remote provider_not_found stays not_ready" not_ready "$(grep "$pat" <<<"$out" | cut -f3 | head -n1)"
# A local provider that is not_ready for another reason stays not ready.
echo auth_failed > "$B/auth-reason-llama.cpp"
rm -rf "$PI_PILOT_HOME/state"
out=$(runlib catalog_rows)
pat=$(printf '^llama[.]cpp\t')
check "local not_ready for another reason stays not_ready" not_ready "$(grep "$pat" <<<"$out" | cut -f3)"
echo ready > "$B/auth-opencode"
rm -f "$B/auth-reason-opencode" "$B/auth-reason-llama.cpp" "$B/auth-llama.cpp" "$PI_PILOT_HOME/models.conf"
grep -v '^llama[.]cpp ' "$B/models.txt" > "$B/models.txt.new" && mv "$B/models.txt.new" "$B/models.txt"
rm -rf "$PI_PILOT_HOME/state"

# rebuild only when stale or --refresh
rm -rf "$PI_PILOT_HOME/state"
runlib catalog_ensure >/dev/null
mtime1=$(stat -c %Y "$PI_PILOT_HOME/state/catalog.tsv" 2>/dev/null || stat -f %m "$PI_PILOT_HOME/state/catalog.tsv")
sleep 1
runlib catalog_ensure >/dev/null
mtime2=$(stat -c %Y "$PI_PILOT_HOME/state/catalog.tsv" 2>/dev/null || stat -f %m "$PI_PILOT_HOME/state/catalog.tsv")
check "no rebuild when fresh" "$mtime1" "$mtime2"
runlib catalog_ensure --refresh >/dev/null
mtime3=$(stat -c %Y "$PI_PILOT_HOME/state/catalog.tsv" 2>/dev/null || stat -f %m "$PI_PILOT_HOME/state/catalog.tsv")
check "rebuild on --refresh" yes "$(truthy [ "$mtime3" -gt "$mtime2" ])"

# ---------------------------------------------------------------- model_tier
echo "== model_tier"
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
rm -rf "$PI_PILOT_HOME/state"
check "glm-5.3-flash tier" mechanical "$(runlib model_tier opencode-go/glm-5.3-flash)"
check "claude-opus-5-5 tier" unrated "$(runlib model_tier opencode/claude-opus-5-5)"

runlib models_main set tier opencode-go/muse-spark-x normal >/dev/null
check "muse-spark hard block" block "$(runlib model_tier opencode-go/muse-spark-x)"

# free-unapproved flow on opencode/beam-free
rm -rf "$PI_PILOT_HOME/state"
check "beam-free initially free-unapproved" free-unapproved "$(runlib model_tier opencode/beam-free)"
runlib models_main approve opencode/beam-free --accept-risks >/dev/null
check "beam-free approved becomes unrated" unrated "$(runlib model_tier opencode/beam-free)"
runlib models_main set tier opencode/beam-free mechanical >/dev/null
check "beam-free with tier rule" mechanical "$(runlib model_tier opencode/beam-free)"
runlib models_main revoke opencode/beam-free >/dev/null
check "beam-free after revoke back to free-unapproved" free-unapproved "$(runlib model_tier opencode/beam-free)"

# github-copilot/kimi-k3 cost 0 without budget
check "copilot kimi-k3 free-unapproved" free-unapproved "$(runlib model_tier github-copilot/kimi-k3)"
runlib models_main set budget github-copilot none >/dev/null
check "copilot kimi-k3 with budget none becomes unrated" unrated "$(runlib model_tier github-copilot/kimi-k3)"

# ---------------------------------------------------------------- approve risks
echo "== approve risks"
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
rm -rf "$PI_PILOT_HOME/state"
out=$(runlib models_main approve opencode/beam-free); code=$?
check "approve without flag exit 65" 65 "$code"
check "approve risk 1" yes "$(truthy grep -q 'logged, retained, or used for training' <<<"$out")"
check "approve risk 2" yes "$(truthy grep -q 'never be allowed in ZDR repositories' <<<"$out")"
check "approve risk 3" yes "$(truthy grep -q 'Rate limits, availability, and quality' <<<"$out")"
check "approve risk 4" yes "$(truthy grep -q 'routed through third parties' <<<"$out")"
check "approve without flag writes nothing" no "$(truthy grep -q 'approve-free' "$PI_PILOT_HOME/models.conf")"

# ---------------------------------------------------------------- set
echo "== set"
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
rm -rf "$PI_PILOT_HOME/state"
out=$(runlib models_main show)
check "show default before set" yes "$(truthy grep -q '(default)' <<<"$out")"
runlib models_main set tier opencode/foo normal >/dev/null
runlib models_main set tier opencode/foo normal >/dev/null
check "set tier twice leaves one line" 1 "$(grep -c '^tier[[:space:]]\+opencode/foo' "$PI_PILOT_HOME/models.conf")"

rm -rf "$PI_PILOT_HOME/state"
runlib models_main set block opencode/bar >/dev/null
check "set block" yes "$(truthy grep -q '^block[[:space:]]\+opencode/bar' "$PI_PILOT_HOME/models.conf")"
runlib models_main set local ollama on >/dev/null
check "set local" yes "$(truthy grep -q '^local[[:space:]]\+ollama[[:space:]]\+on' "$PI_PILOT_HOME/models.conf")"
runlib models_main set budget opencode-go 10/day >/dev/null
check "set budget" yes "$(truthy grep -q '^budget[[:space:]]\+opencode-go[[:space:]]\+10/day' "$PI_PILOT_HOME/models.conf")"
runlib models_main set failover normal github-copilot opencode >/dev/null
check "set failover" yes "$(truthy grep -q '^failover[[:space:]]\+normal[[:space:]]\+github-copilot opencode' "$PI_PILOT_HOME/models.conf")"

rm -rf "$PI_PILOT_HOME/state"
out=$(runlib models_main set unblock '*/muse-spark-*'); code=$?
check "unblock muse-spark exits 65" 65 "$code"

rm -rf "$PI_PILOT_HOME/state"
out=$(runlib models_main set budget opencode-go bad); code=$?
check "bad budget syntax exits 64" 64 "$code"

rm -rf "$PI_PILOT_HOME/state"
out=$(runlib models_main set approve-free opencode/beam-free 2026-11-24); code=$?
check "set approve-free exits 64" 64 "$code"

rm -rf "$PI_PILOT_HOME/state"
out=$(runlib models_main show)
check "show user after set" yes "$(truthy grep -q '(user)' <<<"$out")"

# ---------------------------------------------------------------- block
echo "== block"
# bash 3.2 (macOS) compares mtimes in whole seconds, so a rule written in the same second as
# the catalog does not trigger a rebuild: drop the catalog after every policy change.
setp() { runlib models_main set "$@" >/dev/null; rm -rf "$PI_PILOT_HOME/state"; mkdir -p "$PI_PILOT_HOME/state"; }
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
setp block opencode/claude-opus-5-5
check "block without a tier rule" block "$(runlib model_tier opencode/claude-opus-5-5)"
check "blocked model hidden from models list" no "$(truthy grep -q '^opencode/claude-opus-5-5' <<<"$(runlib models_main list)")"
check "block leaves other models alone" mechanical "$(runlib model_tier opencode-go/glm-5.3-flash)"
setp unblock opencode/claude-opus-5-5
check "unblock restores the model" unrated "$(runlib model_tier opencode/claude-opus-5-5)"
# glm-5.3-flash already has a tier rule, and the block rule is appended after it.
setp block opencode-go/glm-5.3-flash
check "block wins over an earlier tier rule" block "$(runlib model_tier opencode-go/glm-5.3-flash)"
check "blocked rated model leaves failover" no "$(truthy grep -q 'glm-5.3-flash' <<<"$(runlib failover_order mechanical)")"
setp block 'opencode/*'
check "block accepts a glob" block "$(runlib model_tier opencode/claude-opus-5-5)"
check "block wins over free-unapproved" block "$(runlib model_tier opencode/beam-free)"
# Failover can pick a model only because it is the same model as the tier's primary.
setp budget github-copilot none
setp failover complex opencode-go github-copilot
check "canonical match in failover before block" yes "$(truthy grep -q "$(printf '^github-copilot\tkimi-k3')" <<<"$(runlib failover_order complex)")"
setp block github-copilot/kimi-k3
check "blocked canonical match leaves failover" no "$(truthy grep -q "$(printf '^github-copilot\tkimi-k3')" <<<"$(runlib failover_order complex)")"

# ---------------------------------------------------------------- policy write-through
echo "== policy write-through"
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME" "$WORK/dotfiles"
cp "$REPO_DIR/models.default.conf" "$WORK/dotfiles/models.conf"
ln -s "$WORK/dotfiles/models.conf" "$PI_PILOT_HOME/models.conf"
runlib models_main set tier opencode/foo normal >/dev/null
check "symlinked models.conf stays symlink" yes "$(truthy test -L "$PI_PILOT_HOME/models.conf")"
check "symlink target updated" 1 "$(grep -c '^tier[[:space:]]\+opencode/foo' "$WORK/dotfiles/models.conf")"

# ---------------------------------------------------------------- period_bounds
echo "== period_bounds"
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
check "40/month@15 on 2026-11-24" "2026-11-15 2026-12-15" "$(PI_PILOT_TODAY=2026-11-24 runlib period_bounds 40/month@15)"
check "40/month@15 on 2026-11-10" "2026-10-15 2026-11-15" "$(PI_PILOT_TODAY=2026-11-10 runlib period_bounds 40/month@15)"
check "40/month@15 on 2026-01-03" "2025-12-15 2026-01-15" "$(PI_PILOT_TODAY=2026-01-03 runlib period_bounds 40/month@15)"
check "10/week@mon on 2026-11-24" "2026-11-23 2026-11-30" "$(PI_PILOT_TODAY=2026-11-24 runlib period_bounds 10/week@mon)"
check "5/day on 2026-11-24" "2026-11-24 2026-11-25" "$(PI_PILOT_TODAY=2026-11-24 runlib period_bounds 5/day)"
(PI_PILOT_TODAY=2026-11-24 runlib period_bounds 1/month@31) >/dev/null 2>&1; code=$?
check "1/month@31 exits non-zero" no "$(truthy [ "$code" -eq 0 ])"

# ---------------------------------------------------------------- spend / budget
echo "== spend and budget"
today=$(date +%Y-%m-%d)
today_stamp=$(date +%Y%m%d)
yesterday_stamp=$(date -d yesterday +%Y%m%d 2>/dev/null || date -v-1d +%Y%m%d)
month_start=$(date +%Y-%m-01)
next_month=$(date -d "$month_start +1 month" +%Y-%m-%d 2>/dev/null || date -j -v+1m -f "%Y-%m-%d" "$month_start" +%Y-%m-%d)
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
rm -rf "$PI_PILOT_HOME/state"
mkdir -p "$PI_PILOT_HOME/logs/app"
cat > "$PI_PILOT_HOME/logs/app/w1-$today_stamp-120000.summary.md" <<'EOF'
# Pi worker: w1
- Model: opencode-go/kimi-k2.7-code
- Exit code: 0
- Tokens: in 10, out 5
- Cost (USD): 0.50
EOF
cat > "$PI_PILOT_HOME/logs/app/w2-$today_stamp-130000.summary.md" <<'EOF'
# Pi worker: w2
- Model: opencode-go/kimi-k2.7-code
- Exit code: 0
- Tokens: in 10, out 5
- Cost (USD): 0.25
EOF
cat > "$PI_PILOT_HOME/logs/app/w3-$yesterday_stamp-130000.summary.md" <<'EOF'
# Pi worker: w3
- Model: opencode-go/kimi-k2.7-code
- Exit code: 0
- Tokens: in 10, out 5
- Cost (USD): 0.99
EOF
out=$(runlib provider_spend opencode-go "$today")
check "spend inside period" "0.7500 0" "$out"

cat > "$PI_PILOT_HOME/logs/app/w4-$today_stamp-140000.summary.md" <<'EOF'
# Pi worker: w4
- Model: opencode-go/kimi-k2.7-code
- Exit code: 0
- Tokens: in 1000000, out 0
- Cost (USD): 0
EOF
out=$(runlib provider_spend opencode-go "$today")
check "spend with cost 0 estimate" "0.8500 1" "$out"

runlib models_main set budget opencode-go 1/month@1 >/dev/null
bs=$(runlib budget_status opencode-go)
check "budget pct >= 75" yes "$(truthy awk '{exit ($3 >= 75 ? 0 : 1)}' <<<"$bs")"

# ---------------------------------------------------------------- provider_mark_quota
echo "== provider_mark_quota"
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
rm -rf "$PI_PILOT_HOME/state"
mkdir -p "$PI_PILOT_HOME/state"
now=$(date +%s)
runlib provider_mark_quota opencode-go "402 Payment Required" >/dev/null
until=$(jq -r '.["opencode-go"].exhausted_until' "$PI_PILOT_HOME/state/providers.json")
check "one quota about 1h ahead" yes "$(truthy [ "$((until - now))" -ge 3500 ] && [ "$((until - now))" -le 3700 ])"

rm -rf "$PI_PILOT_HOME/state"
mkdir -p "$PI_PILOT_HOME/state"
runlib provider_mark_quota opencode-go "402" >/dev/null
runlib provider_mark_quota opencode-go "402" >/dev/null
runlib provider_mark_quota opencode-go "402" >/dev/null
until=$(jq -r '.["opencode-go"].exhausted_until' "$PI_PILOT_HOME/state/providers.json")
reset_epoch=$(date -d "$next_month 00:00:00" +%s 2>/dev/null || date -j -f "%Y-%m-%d %H:%M:%S" "$next_month 00:00:00" +%s)
check "three quotas without budget ~24h" yes "$(truthy [ "$((until - now))" -ge 86000 ] && [ "$((until - now))" -le 87000 ])"

runlib models_main set budget opencode-go 1/month@1 >/dev/null
rm -rf "$PI_PILOT_HOME/state/providers.json"
mkdir -p "$PI_PILOT_HOME/state"
runlib provider_mark_quota opencode-go "402" >/dev/null
runlib provider_mark_quota opencode-go "402" >/dev/null
runlib provider_mark_quota opencode-go "402" >/dev/null
until=$(jq -r '.["opencode-go"].exhausted_until' "$PI_PILOT_HOME/state/providers.json")
check "three quotas with budget until reset" "$reset_epoch" "$until"

rm -rf "$PI_PILOT_HOME/state/providers.json"
mkdir -p "$PI_PILOT_HOME/state"
old=$((now - 90000))
jq -n --argjson old "$old" '{"opencode-go": {exhausted_until: 0, reason: "", quota_errors: [$old,$old]}}' > "$PI_PILOT_HOME/state/providers.json"
runlib provider_mark_quota opencode-go "402" >/dev/null
count=$(jq -r '.["opencode-go"].quota_errors | length' "$PI_PILOT_HOME/state/providers.json")
check "old quota entries pruned" 1 "$count"

# ---------------------------------------------------------------- failover and default_model
echo "== failover"
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
rm -rf "$PI_PILOT_HOME/state"
out=$(runlib failover_order normal | head -n1)
expected=$(printf 'opencode-go\tkimi-k2.7-code\trated normal; price 0.6+2.5')
check "failover_order normal first line" "$expected" "$out"

rm -rf "$PI_PILOT_HOME/state"
runlib models_main set budget github-copilot none >/dev/null
runlib provider_mark_quota opencode-go "402 Payment Required" >/dev/null
out=$(runlib default_model complex)
expected=$(printf 'github-copilot/kimi-k3\tfailover: opencode-go 402 Payment Required — canonical moonshot/kimi-k3; price 0+0')
check "default_model complex failover" "$expected" "$out"

rm -rf "$PI_PILOT_HOME/state"
echo invalid > "$B/auth-github-copilot"
runlib provider_mark_quota opencode-go "402" >/dev/null
runlib provider_mark_quota opencode-go "402" >/dev/null
runlib provider_mark_quota opencode-go "402" >/dev/null
out=$(runlib default_model complex); code=$?
check "default_model complex exits 1 when all unavailable" 1 "$code"
echo ready > "$B/auth-github-copilot"

rm -rf "$PI_PILOT_HOME/state"
runlib models_main set failover normal ollama >/dev/null
out=$(runlib failover_order normal)
# ollama has no normal-rated model and no canonical/family match to the primary opencode-go/kimi-k2.7-code,
# so it is skipped; the explicit list contains no other provider, so the order is empty.
check "explicit failover normal ollama skips non-qualifying" "" "$out"

# rated model branch must pick by policy rule order, not catalog order
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
cat > "$PI_PILOT_HOME/models.conf" <<'EOF'
tier opencode-go/kimi-k2.7-code mechanical
tier opencode-go/glm-5.3-flash mechanical
EOF
out=$(runlib failover_order mechanical | head -n1)
expected=$(printf 'opencode-go\tkimi-k2.7-code\trated mechanical; price 0.6+2.5')
check "failover_order mechanical obeys policy rule order" "$expected" "$out"

rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
out=$(runlib default_model mechanical)
expected=$(printf 'opencode-go/glm-5.3-flash\trated mechanical; price 0.1+0.4')
check "default_model mechanical uses shipped policy rule order" "$expected" "$out"

# auto failover only includes configured providers
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
pat=$(printf '^github-copilot\t')
check "failover_order normal excludes unbudgeted copilot" no "$(truthy grep -q "$pat" <<<"$(runlib failover_order normal)")"

rm -rf "$PI_PILOT_HOME/state"
runlib models_main set budget github-copilot none >/dev/null
check "failover_order normal includes copilot with budget none" yes "$(truthy grep -q "$pat" <<<"$(runlib failover_order normal)")"

rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
cat > "$PI_PILOT_HOME/models.conf" <<'EOF'
tier opencode-go/kimi-k2.7-code normal
tier ollama/llama4 normal
EOF
pat=$(printf '^ollama\t')
check "failover_order normal keeps local provider without budget" yes "$(truthy grep -q "$pat" <<<"$(runlib failover_order normal)")"

rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
pat=$(printf '^github-copilot\t')
runlib models_main set failover normal github-copilot >/dev/null
check "explicit failover keeps provider without budget" yes "$(truthy grep -q "$pat" <<<"$(runlib failover_order normal)")"

rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
out=$(runlib models_main failover normal)
check "models failover normal notes excluded unbudgeted provider" yes "$(truthy grep -q '(not configured) github-copilot/kimi-k3' <<<"$out")"

# zdr
echo "== zdr"
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
rm -rf "$PI_PILOT_HOME/state"
runlib models_main set tier ollama/llama4 mechanical >/dev/null
out=$(PI_PILOT_ZDR_MODELS="glm-5.3-flash github-copilot/kimi-k3" runlib failover_order mechanical zdr)
pat1=$(printf '^opencode-go\tglm-5.3-flash\t')
pat2=$(printf '^ollama\t')
pat3=$(printf '^opencode\t')
check "zdr mechanical keeps allowlisted" yes "$(truthy grep -q "$pat1" <<<"$out")"
check "zdr mechanical keeps local" yes "$(truthy grep -q "$pat2" <<<"$out")"
check "zdr mechanical excludes unlisted opencode" no "$(truthy grep -q "$pat3" <<<"$out")"
check "zdr mechanical excludes unlisted opencode-go deepseek" no "$(truthy grep -q 'deepseek' <<<"$out")"

# ---------------------------------------------------------------- OpenCode Go usage endpoint
echo "== go-usage"
rm -rf "$PI_PILOT_HOME"; mkdir -p "$PI_PILOT_HOME/state"
GU="$WORK/go-usage"; mkdir -p "$GU"
cat > "$GU/ok.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":33,"resetsAt":"2026-11-25T05:27:44.000Z"},"weekly":{"status":"ok","percent":16,"resetsAt":"2026-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":71,"resetsAt":"2026-11-30T20:09:27.000Z"}}}
EOF
cat > "$GU/limited.json" <<'EOF'
{"usage":{"rolling":{"status":"ok","percent":10,"resetsAt":"2026-11-25T05:27:44.000Z"},"weekly":{"status":"rate-limited","percent":100,"resetsAt":"2026-11-30T00:00:00.000Z"},"monthly":{"status":"ok","percent":60,"resetsAt":"2026-11-30T20:09:27.000Z"}}}
EOF
export PI_PILOT_GO_USAGE_URL="file://$GU/ok.json"
runlib models_main set budget github-copilot go-usage >/dev/null 2>&1; check "go-usage only for opencode-go" 64 "$?"
runlib models_main set budget opencode-go go-usage >/dev/null 2>&1; check "set budget go-usage" 0 "$?"
check "budget_status go-usage binding window" "- go 71 2026-11-30 month" "$(runlib budget_status opencode-go)"
check "go usage line" "5h 33%, week 16%, month 71%" "$(runlib go_usage_line)"
check "go_usage_windows 3 lines" "5h 33 2026-11-25T05:27:44.000Z
week 16 2026-11-30T00:00:00.000Z
month 71 2026-11-30T20:09:27.000Z" "$(runlib go_usage_windows)"
check "go-usage counts as configured budget" yes "$(truthy runlib _policy_has_budget opencode-go)"
check "71% not exhausted" no "$(truthy runlib provider_exhausted opencode-go)"
check "providers listing shows go-usage" yes "$(truthy grep -q 'go-usage (5h 33%, week 16%, month 71%; binding: month 71%' <<<"$(runlib models_main --providers 2>/dev/null)")"

rm -f "$STATE_DIR/go-usage.json"
export PI_PILOT_GO_USAGE_URL="file://$GU/limited.json"
check "rate-limited window counts as 100" "- go 100 2026-11-30 week" "$(runlib budget_status opencode-go)"
check "rate-limited provider exhausted" yes "$(truthy runlib provider_exhausted opencode-go)"
check "go_usage_windows rate-limited is 100" "5h 10 2026-11-25T05:27:44.000Z
week 100 2026-11-30T00:00:00.000Z
month 60 2026-11-30T20:09:27.000Z" "$(runlib go_usage_windows)"

# Cache: a fresh cache is used without refetching; the hook mode never fetches.
export PI_PILOT_GO_USAGE_URL="file://$GU/ok.json"
check "fresh cache reused" "- go 100 2026-11-30 week" "$(runlib budget_status opencode-go)"
check "hook mode reads stale cache" "- go 100 2026-11-30 week" "$(PI_PILOT_GO_USAGE_MAX_AGE=0 PI_PILOT_CATALOG_NO_REBUILD=1 runlib budget_status opencode-go)"
rm -f "$STATE_DIR/go-usage.json"
check "hook mode without cache: no budget, no fetch" none "$(PI_PILOT_CATALOG_NO_REBUILD=1 runlib budget_status opencode-go)"
check "hook mode left no cache behind" no "$(truthy test -f "$STATE_DIR/go-usage.json")"
rm -f "$STATE_DIR/go-usage.json"
out=$(PI_PILOT_CATALOG_NO_REBUILD=1 runlib go_usage_windows 2>/dev/null; echo $?); check "go_usage_windows no data rc 1" "1" "$out"
: > "$STATE_DIR/go-usage.json"
out=$(runlib go_usage_windows 2>/dev/null; echo $?); check "go_usage_windows empty cache rc 1" "1" "$out"
out=$(runlib go_usage_windows 2>/dev/null); check "go_usage_windows empty cache no output" "" "$out"
check "max-age 0 refetches" "- go 71 2026-11-30 month" "$(PI_PILOT_GO_USAGE_MAX_AGE=0 runlib budget_status opencode-go)"

# Bad response: keep the last good cache.
printf 'not json' > "$GU/bad.json"
check "bad response keeps last cache" "- go 71 2026-11-30 month" "$(PI_PILOT_GO_USAGE_MAX_AGE=0 PI_PILOT_GO_USAGE_URL="file://$GU/bad.json" runlib budget_status opencode-go)"

# The API key never reaches argv or the cache: a fake curl records its argv and stdin.
CB="$WORK/curlbin"; mkdir -p "$CB"
cat > "$CB/curl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" > "$GU/curl-argv"
cat > "$GU/curl-stdin"
out=""; prev=""
for a in "\$@"; do [ "\$prev" = -o ] && out="\$a"; prev="\$a"; done
cp "$GU/ok.json" "\$out"
EOF
chmod +x "$CB/curl"
rm -f "$STATE_DIR/go-usage.json"
PATH="$CB:$PATH" PI_PILOT_GO_USAGE_URL="https://example.invalid/usage" runlib budget_status opencode-go >/dev/null
check "https fetch used the endpoint" yes "$(truthy grep -q 'example.invalid/usage' "$GU/curl-argv")"
check "api key not in curl argv" no "$(truthy grep -q 'SECRETKEY' "$GU/curl-argv")"
check "api key passed on stdin" yes "$(truthy grep -q 'Authorization: Bearer SECRETKEY-TEST-123' "$GU/curl-stdin")"
check "api key not in cache" no "$(truthy grep -q 'SECRETKEY' "$STATE_DIR/go-usage.json")"
unset PI_PILOT_GO_USAGE_URL

echo "== extension and zdr rules"
echo 'export default function () {}' > "$WORK/ext.ts"
mkdir -p "$WORK/ext-dir"
check "auth provider defaults to itself" github-copilot-auto "$(runlib policy_auth_provider github-copilot-auto)"
check "no extension path by default" no "$(truthy runlib policy_extension_path github-copilot-auto)"
( runlib models_main set extension github-copilot-auto "$WORK/missing.ts" ) >/dev/null 2>&1; check "missing extension file refused" 65 "$?"
( runlib models_main set extension github-copilot-auto "$WORK/ext.ts" github-copilot ) >/dev/null 2>&1; check "set extension" 0 "$?"
check "extension path read back" "$WORK/ext.ts" "$(runlib policy_extension_path github-copilot-auto)"
check "auth provider read back" github-copilot "$(runlib policy_auth_provider github-copilot-auto)"
( runlib models_main set extension github-copilot-auto "$WORK/ext-dir" ) >/dev/null 2>&1; check "set directory extension" 0 "$?"
check "directory extension source preserved" "$WORK/ext-dir" "$(runlib policy_extension_path github-copilot-auto)"
( runlib models_main set extension github-copilot-auto npm:pi-web-access ) >/dev/null 2>&1; check "set npm extension" 0 "$?"
check "npm extension source preserved" npm:pi-web-access "$(runlib policy_extension_path github-copilot-auto)"
( runlib models_main set extension github-copilot-auto git:github.com/acme/ext.git ) >/dev/null 2>&1; check "set git extension" 0 "$?"
check "git extension source preserved" git:github.com/acme/ext.git "$(runlib policy_extension_path github-copilot-auto)"
( runlib models_main set extension github-copilot-auto relative.ts ) >/dev/null 2>&1; check "relative extension refused" 64 "$?"
( runlib models_main set extension github-copilot-auto foo:bar ) >/dev/null 2>&1; check "unknown extension scheme refused" 64 "$?"
( runlib models_main set extension github-copilot-auto npm: ) >/dev/null 2>&1; check "empty npm extension refused" 64 "$?"
( runlib models_main set extension github-copilot-auto 'npm:has space' ) >/dev/null 2>&1; check "whitespace extension refused" 64 "$?"
( runlib models_main set extension github-copilot-auto "$WORK/ext.ts" ) >/dev/null 2>&1
check "set extension replaces the rule" 1 "$(grep -c '^extension' "$PI_PILOT_HOME/models.conf")"
check "auth provider defaults without third field" github-copilot-auto "$(runlib policy_auth_provider github-copilot-auto)"
( runlib models_main set zdr kimi-k3 on ) >/dev/null 2>&1; check "zdr needs provider/model" 64 "$?"
( runlib models_main set zdr github-copilot/gpt-5.3-codex on ) >/dev/null 2>&1
check "zdr rule joins env list" yes "$(truthy grep -q 'github-copilot/gpt-5.3-codex' <<<"$(PI_PILOT_ZDR_MODELS=glm-5.3-flash runlib zdr_models)")"
check "zdr rule keeps env entries" yes "$(truthy grep -q 'glm-5.3-flash' <<<"$(PI_PILOT_ZDR_MODELS=glm-5.3-flash runlib zdr_models)")"
check "zdr rule allows in failover" yes "$(truthy runlib _is_zdr_allowed github-copilot/gpt-5.3-codex)"
( runlib models_main set zdr github-copilot/gpt-5.3-codex off ) >/dev/null 2>&1
check "zdr off removes" no "$(truthy runlib _is_zdr_allowed github-copilot/gpt-5.3-codex)"
( runlib models_main set extension github-copilot-auto none ) >/dev/null 2>&1
check "extension none removes" no "$(truthy runlib policy_extension_path github-copilot-auto)"

echo "== zdr-repo rules"
rm -f "$PI_PILOT_HOME/models.conf"
check "zdr_repos empty by default" "" "$(runlib zdr_repos | tr -d ' ')"
( runlib models_main set zdr-repo Acme-API on ) >/dev/null 2>&1; check "set zdr-repo rc" 0 "$?"
check "set zdr-repo lowercases name" "acme-api" "$(runlib zdr_repos | tr -d ' ')"
check "zdr_repos keeps env entries" "env-repo acme-api" "$(PI_PILOT_ZDR_REPOS=env-repo; runlib zdr_repos)"
( runlib models_main set zdr-repo Acme-API on ) >/dev/null 2>&1
check "zdr-repo rule replaced, not repeated" 1 "$(grep -c '^zdr-repo' "$PI_PILOT_HOME/models.conf")"
( runlib models_main set zdr-repo Acme-API off ) >/dev/null 2>&1; check "zdr-repo off rc" 0 "$?"
check "zdr-repo off removes" "" "$(runlib zdr_repos | tr -d ' ')"
check "zdr-repo rejects a name with a space" 64 "$(runlib models_main set zdr-repo "a b" on >/dev/null 2>&1; echo $?)"
check "zdr-repo rejects an extra argument" 64 "$(runlib models_main set zdr-repo x on extra >/dev/null 2>&1; echo $?)"
rm -f "$PI_PILOT_HOME/models.conf"

echo "== prefer-local and elo settings"
rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; rm -f "$PI_PILOT_HOME/models.conf"
setp() { ( runlib models_main set "$@" ) >/dev/null 2>&1; echo $?; }
check "prefer-local default" "margin 200" "$(runlib policy_prefer_local normal)"
check "set prefer-local off rc" 0 "$(setp prefer-local off)"
check "prefer-local off applies to all" off "$(runlib policy_prefer_local complex)"
check "set tier rule rc" 0 "$(setp prefer-local normal margin 150)"
check "tier rule beats all" "margin 150" "$(runlib policy_prefer_local normal)"
check "other tier keeps all" off "$(runlib policy_prefer_local mechanical)"
setp prefer-local always >/dev/null; setp prefer-local all always >/dev/null
check "all rule replaced, not repeated" 1 "$(grep -c '^prefer-local	all	' "$PI_PILOT_HOME/models.conf")"
check "tier rule beats a later all rule" "margin 150" "$(runlib policy_prefer_local normal)"
check "margin zero valid" 0 "$(setp prefer-local margin 0)"
for bad in "sometimes" "margin" "margin abc" "margin -5" "margin 1 2" "always 3" "normal" "weird always"; do
  # shellcheck disable=SC2086
  check "prefer-local rejects: $bad" 64 "$(setp prefer-local $bad)"
done
check "prefer-local rejects empty" 64 "$(setp prefer-local)"
check "bad input changed nothing" "margin 0" "$(runlib policy_prefer_local mechanical)"
check "elo defaults" "32 16 10 5 50" "$(for k in k-new k provisional-games min-games cost-margin; do runlib policy_elo $k; done | paste -sd' ' -)"
check "set elo rc" 0 "$(setp elo min-games 3)"
check "set elo value" 3 "$(runlib policy_elo min-games)"
setp elo min-games 4 >/dev/null
check "elo rule replaced, not repeated" 1 "$(grep -c '^elo	min-games	' "$PI_PILOT_HOME/models.conf")"
check "elo rejects unknown key" 64 "$(setp elo speed 3)"
check "elo rejects non-number" 64 "$(setp elo k fast)"
check "elo rejects missing value" 64 "$(setp elo k)"
check "policy_elo unknown key rc" 1 "$(runlib policy_elo speed >/dev/null; echo $?)"
rm -f "$PI_PILOT_HOME/models.conf"; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"

echo "== policy change with the same date as the catalog"
rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; rm -f "$PI_PILOT_HOME/models.conf"
for p in opencode-go github-copilot opencode; do echo ready > "$B/auth-$p"; done
runlib models_main set budget github-copilot none >/dev/null 2>&1
runlib models_main set tier github-copilot/kimi-k3 normal >/dev/null 2>&1
check "same date: first tier" normal "$(runlib model_tier github-copilot/kimi-k3)"
runlib catalog_ensure --refresh >/dev/null 2>&1
runlib models_main set tier github-copilot/kimi-k3 complex >/dev/null 2>&1
touch -r "$STATE_DIR/catalog.tsv" "$PI_PILOT_HOME/models.conf"
runlib catalog_ensure >/dev/null 2>&1
check "same date: catalog has the new tier" complex "$(awk -F'\t' '$1 == "github-copilot" && $2 == "kimi-k3" { print $5 }' "$STATE_DIR/catalog.tsv")"
touch -t 202001010000 "$PI_PILOT_HOME/models.conf"; printf 'marker\tkept\n' >> "$STATE_DIR/catalog.tsv"
runlib catalog_ensure >/dev/null 2>&1
check "older policy does not rebuild the catalog" 1 "$(grep -c '^marker' "$STATE_DIR/catalog.tsv")"
rm -f "$PI_PILOT_HOME/models.conf"; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"

echo "== tier_up and tier_candidates"
rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; rm -f "$PI_PILOT_HOME/models.conf"
for p in opencode-go github-copilot opencode; do echo ready > "$B/auth-$p"; done
check "tier_up mechanical" normal "$(runlib tier_up mechanical)"
check "tier_up normal" complex "$(runlib tier_up normal)"
check "tier_up complex empty" "" "$(runlib tier_up complex)"
check "tier_up complex rc" 1 "$(runlib tier_up complex >/dev/null; echo $?)"
check "tier_candidates normal default" "opencode-go/kimi-k2.7-code" "$(runlib tier_candidates normal)"
check "tier_candidates muse never" no "$(runlib tier_candidates mechanical | grep -q muse && echo yes || echo no)"
runlib models_main set tier github-copilot/kimi-k3 complex >/dev/null 2>&1
check "tier_candidates unbudgeted provider excluded" "opencode-go/kimi-k3" "$(runlib tier_candidates complex)"
runlib models_main set budget github-copilot none >/dev/null 2>&1
check "tier_candidates budgeted provider included" "github-copilot/kimi-k3 opencode-go/kimi-k3 " \
  "$(runlib tier_candidates complex | sort | tr '\n' ' ')"
check "tier_candidates zdr filter" "opencode-go/kimi-k3" \
  "$(PI_PILOT_ZDR_MODELS="opencode-go/kimi-k3" runlib tier_candidates complex zdr)"
check "models suggest without ratings lib dies" 65 "$(runlib models_main suggest implementer >/dev/null 2>&1; echo $?)"

echo "== local first"
rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
cat > "$PI_PILOT_HOME/models.conf" <<'CONF'
tier	opencode-go/glm-5.3-flash	mechanical
tier	opencode-go/kimi-k2.7-code	normal
tier	opencode-go/kimi-k3	complex
tier	ollama/llama4	normal
block	*/muse-spark-*
CONF
firstof() { runlib failover_order "$1" | head -n 1 | cut -f1,2 | tr '\t' '/'; }
check "auto: local first" "ollama/llama4" "$(firstof normal)"
check "auto: subscription still listed" "opencode-go/kimi-k2.7-code" "$(runlib failover_order normal | sed -n 2p | cut -f1,2 | tr '\t' '/')"
check "local serves lower tier" "ollama/llama4" "$(firstof mechanical)"
check "serving-down reason" "rated normal, serves mechanical" "$(runlib failover_order mechanical | head -n 1 | cut -f3 | cut -d';' -f1)"
check "local never serves higher tier" "opencode-go/kimi-k3" "$(firstof complex)"
check "local never a candidate of a higher tier" no "$(runlib tier_candidates complex | grep -q ollama && echo yes || echo no)"
check "default_model says local preferred" yes "$(runlib default_model normal | grep -q 'local preferred' && echo yes || echo no)"
check "candidates: serving-down local first" "ollama/llama4 opencode-go/glm-5.3-flash " "$(runlib tier_candidates mechanical | tr '\n' ' ')"
check "candidates: zdr keeps local" "ollama/llama4" "$(PI_PILOT_ZDR_MODELS="x/none" runlib tier_candidates normal zdr)"
runlib models_main set prefer-local off >/dev/null
check "off: subscription first" "opencode-go/kimi-k2.7-code" "$(firstof normal)"
check "off: no serving down" "opencode-go/glm-5.3-flash " "$(runlib tier_candidates mechanical | tr '\n' ' ')"
runlib models_main set prefer-local always >/dev/null
check "always: local first" "ollama/llama4" "$(firstof normal)"
runlib models_main set failover normal opencode-go local >/dev/null
check "explicit failover keeps user order" "opencode-go/kimi-k2.7-code" "$(firstof normal)"
rm -f "$PI_PILOT_HOME/models.conf"; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"
# ---------------------------------------------------------------- auto tiers
echo "== auto tiers from the providers connected in Pi"
cat > "$WORK/auto.dev.json" <<'EOF'
{
  "anthropic": {"models": {
    "claude-haiku-5-5":  {"cost": {"input": 0.1, "output": 0.5}, "release_date": "2026-10-07"},
    "claude-sonnet-5":   {"cost": {"input": 2, "output": 10}, "release_date": "2026-06-29"},
    "claude-sonnet-5-5": {"cost": {"input": 2, "output": 10}, "release_date": "2026-09-28"},
    "claude-opus-5-5":   {"cost": {"input": 4, "output": 20}, "release_date": "2026-09-22"}}},
  "openai": {"models": {
    "gpt-6-luna":           {"cost": {"input": 0.1, "output": 0.5}, "release_date": "2026-09-22"},
    "gpt-6-sol":            {"cost": {"input": 2, "output": 10}, "release_date": "2026-09-22"},
    "gpt-6-sol-healthcare": {"cost": {"input": 2, "output": 10}, "release_date": "2026-12-11"},
    "gpt-6-old":            {"cost": {"input": 2, "output": 10}, "release_date": "2026-12-12", "status": "deprecated"}}},
  "deepseek": {"models": {"deepseek-flash": {"cost": {"input": 0.15, "output": 0.6}, "release_date": "2026-08-01"}}},
  "openrouter": {"models": {
    "moonshotai/kimi-k2.7-code": {"cost": {"input": 0.6, "output": 3.5}, "release_date": "2026-05-01"},
    "acme/newest":               {"cost": {"input": 1, "output": 5}, "release_date": "2026-12-01"},
    "acme/gift":                 {"cost": {"input": 0, "output": 0}, "release_date": "2026-12-02"}}},
  "opencode-go": {"models": {"kimi-k2.7-code": {"cost": {"input": 0.6, "output": 2.5}, "release_date": "2026-05-01"}}}
}
EOF
cp "$B/models.txt" "$WORK/models.txt.bak"
cp "$PI_CODING_AGENT_DIR/auth.json" "$WORK/auth.json.bak" 2>/dev/null || :
# accounts <auth.json> <provider/model>...: what Pi has connected.
accounts() {
  local pm
  printf '%s\n' "$1" > "$PI_CODING_AGENT_DIR/auth.json"; shift
  : > "$B/models.txt"
  for pm in "$@"; do printf '%s %s 1M 128K yes no\n' "${pm%%/*}" "${pm#*/}" >> "$B/models.txt"; done
}
auto_reset() { rm -f "$PI_PILOT_HOME/models.conf"; rm -rf "$STATE_DIR"; mkdir -p "$STATE_DIR"; rm -f "$B"/auth-*; }
autolib() { ( export PI_PILOT_MODELS_DEV_URL="file://$WORK/auto.dev.json"; . "$REPO_DIR/lib/pi-pilot-models.sh"; "$@" ); }
pickof() { autolib default_model "$1" ${2:+"$2"} | cut -f1; }
claude="anthropic/claude-haiku-5-5 anthropic/claude-sonnet-5 anthropic/claude-sonnet-5-5 anthropic/claude-opus-5-5"

auto_reset; accounts '{"anthropic":{"type":"oauth"}}' $claude
check "claude only: mechanical" anthropic/claude-haiku-5-5 "$(pickof mechanical)"
check "claude only: normal is the newest" anthropic/claude-sonnet-5-5 "$(pickof normal)"
check "claude only: complex" anthropic/claude-opus-5-5 "$(pickof complex)"
check "auto reason is visible" "auto-rated normal; price 2+10" "$(autolib default_model normal | cut -f2)"
check "auto model has a tier" normal "$(autolib model_tier anthropic/claude-sonnet-5-5)"
check "other models stay unrated" unrated "$(autolib model_tier anthropic/claude-sonnet-5)"
check "models show lists generated tiers" yes "$(truthy grep -q 'claude-sonnet-5-5.normal' <<<"$(autolib models_main show)")"
check "a ZDR repo gets no auto model" "" "$(pickof normal zdr)"

autolib models_main set tier anthropic/claude-sonnet-5 normal >/dev/null
check "a user rule wins" anthropic/claude-sonnet-5 "$(pickof normal)"
autolib models_main set block 'anthropic/*' >/dev/null
check "blocked models are never generated" "" "$(pickof normal)"
auto_reset
autolib models_main set tier anthropic/claude-sonnet-5-5 unrated >/dev/null
check "a model the user left unrated is skipped" anthropic/claude-sonnet-5 "$(pickof normal)"
autolib models_main set auto-tiers off >/dev/null
check "auto-tiers off" "" "$(pickof normal)"
autolib models_main set auto-tiers on >/dev/null
check "auto-tiers on again" anthropic/claude-sonnet-5 "$(pickof normal)"
( autolib models_main set auto-tiers maybe ) >/dev/null 2>&1; check "auto-tiers rejects other values" 64 "$?"

auto_reset; accounts '{"openai-codex":{"type":"oauth"}}' openai-codex/gpt-6-luna openai-codex/gpt-6-sol openai-codex/gpt-6-sol-healthcare openai-codex/gpt-6-old
check "subscription unknown to models.dev uses the lab's prices" openai-codex/gpt-6-luna "$(pickof mechanical)"
check "variants and deprecated models lose" openai-codex/gpt-6-sol "$(pickof normal)"

auto_reset; accounts '{"openrouter":{"type":"api_key"}}' openrouter/acme/newest openrouter/acme/gift openrouter/moonshotai/kimi-k2.7-code
check "a model the shipped policy rates wins on any provider" openrouter/moonshotai/kimi-k2.7-code "$(pickof normal)"
check "free models still need approval" free-unapproved "$(autolib model_tier openrouter/acme/gift)"

auto_reset; accounts '{"deepseek":{"type":"api_key"}}' deepseek/deepseek-flash
check "neighbour tier serves an empty one" deepseek/deepseek-flash "$(pickof normal)"
auto_reset; accounts '{"anthropic":{"type":"oauth"}}' anthropic/claude-opus-5-5
check "complex never serves a lower tier" "" "$(pickof normal)"

auto_reset; accounts '{"deepseek":{"type":"api_key"},"anthropic":{"type":"oauth"}}' deepseek/deepseek-flash $claude
check "subscriptions come before API keys" anthropic/claude-haiku-5-5 "$(pickof mechanical)"

auto_reset; accounts '{"opencode-go":{"type":"api_key"},"anthropic":{"type":"oauth"}}' opencode-go/kimi-k2.7-code $claude
check "a connected rated provider keeps its tier" opencode-go/kimi-k2.7-code "$(pickof normal)"
echo not_ready > "$B/auth-opencode-go"; autolib catalog_ensure --refresh
check "opencode-go listed but not connected" anthropic/claude-sonnet-5-5 "$(pickof normal)"

auto_reset; accounts '{}' ollama/llama4
check "only a local model" ollama/llama4 "$(pickof normal)"
check "local model serves mechanical too" ollama/llama4 "$(pickof mechanical)"
accounts '{"anthropic":{"type":"oauth"}}' ollama/llama4 $claude
check "a new login is noticed without --refresh" anthropic/claude-sonnet-5-5 "$(pickof normal)"
touch -t 203001010000 "$PI_CODING_AGENT_DIR/auth.json"; before=$(cat "$STATE_DIR/catalog.tsv"); echo "x y 1 1 y n" >> "$B/models.txt"
autolib catalog_ensure
check "a token refresh does not rebuild the catalog" "$before" "$(cat "$STATE_DIR/catalog.tsv")"
check "no credentials in the state directory" no "$(truthy grep -rq 'key' "$STATE_DIR/auth-providers" "$STATE_DIR/auto-tiers")"

auto_reset
mv "$WORK/models.txt.bak" "$B/models.txt"
if [ -f "$WORK/auth.json.bak" ]; then mv "$WORK/auth.json.bak" "$PI_CODING_AGENT_DIR/auth.json"; else rm -f "$PI_CODING_AGENT_DIR/auth.json"; fi

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
