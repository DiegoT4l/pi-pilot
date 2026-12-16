#!/bin/bash
# Scenario tests for install.sh. Runs against a throwaway HOME with a fake `security`
# command; the real ~/.claude, ~/.pi, ~/.pi-pilot, shell rc files, and Keychain are
# never touched.
#
# Usage: tests/install-test.sh

set -u

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd -P)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/pi-pilot-install-tests.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT

# Never let caller overrides point the installer at real config.
unset PI_PILOT_BIN_DIR CLAUDE_CONFIG_DIR PI_CODING_AGENT_DIR PI_PILOT_HOME PI_PILOT_KEYCHAIN_SERVICE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

FAKE="$WORK/fakebin"
mkdir -p "$FAKE"
# Fake `security`: the item "exists" (exit 0) and nothing is ever printed.
printf '#!/bin/sh\nexit 0\n' > "$FAKE/security"
chmod +x "$FAKE/security"
BASE_PATH="/usr/bin:/bin:/usr/sbin:/sbin"
for t in jq git perl; do
  p=$(command -v "$t") && BASE_PATH="$(dirname "$p"):$BASE_PATH"
done

pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; pass=$((pass + 1)); else echo "FAIL $1: expected '$2', got '$3'"; fail=$((fail + 1)); fi; }

new_home() {
  H=$(mktemp -d "$WORK/home.XXXXXX")
  mkdir -p "$H/.claude" "$H/.pi/agent"
  touch "$H/.zshrc"
}
inst() { HOME="$H" SHELL=/bin/zsh PATH="$FAKE:$BASE_PATH" "$REPO_DIR/install.sh" "$@" >"$WORK/last.log" 2>&1; }
repo_snapshot() { find "$REPO_DIR/bin" "$REPO_DIR/skill" "$REPO_DIR/install.sh" -exec cksum {} + 2>/dev/null | sort; }

repo_state_before=$(repo_snapshot)

echo "== fresh install"
new_home
echo '{"permissions":{"allow":["x"]}}' > "$H/.claude/settings.json"
echo '{"github-copilot":{"type":"oauth"}}' > "$H/.pi/agent/auth.json"
inst; check "exit 0" 0 "$?"
check "launcher symlinked" "$REPO_DIR/bin/pi-pilot" "$(readlink "$H/.local/bin/pi-pilot")"
check "skill symlinked" "$REPO_DIR/skill/pi-pilot" "$(readlink "$H/.claude/skills/pi-pilot")"
check "settings keeps allow" '["x"]' "$(jq -c .permissions.allow "$H/.claude/settings.json")"
check "settings additionalDirectories" '["~/.pi-pilot"]' "$(jq -c .permissions.additionalDirectories "$H/.claude/settings.json")"
check "auth keeps other providers" oauth "$(jq -r '.["github-copilot"].type' "$H/.pi/agent/auth.json")"
check "auth key command" "!security find-generic-password -ws 'opencode-go'" "$(jq -r '.["opencode-go"].key' "$H/.pi/agent/auth.json")"
check "auth mode 600" 600 "$(stat -c %a "$H/.pi/agent/auth.json" 2>/dev/null || stat -f %Lp "$H/.pi/agent/auth.json")"
check "state dirs" yes "$([ -d "$H/.pi-pilot/worktrees" ] && [ -d "$H/.pi-pilot/drafts" ] && echo yes || echo no)"

echo "== idempotency"
inst; inst
check "PATH line written once" 1 "$(grep -c '# pi-pilot' "$H/.zshrc")"
check "additionalDirectories not duplicated" 1 "$(jq '.permissions.additionalDirectories | length' "$H/.claude/settings.json")"
check "no tmp files left" 0 "$(find "$H/.claude" "$H/.pi" -name '*.tmp.*' | wc -l | tr -d ' ')"

echo "== dry run changes nothing"
rm "$H/.local/bin/pi-pilot"
before_links=$(find "$H" | sort)
inst --dry-run
check "dry-run exit 0" 0 "$?"
check "dry-run left files unchanged" "$before_links" "$(find "$H" | sort)"
inst

echo "== copy/symlink switches within the same second never touch the repo"
new_home
inst; inst --copy; inst; inst --copy; inst
check "repo files unchanged" "$repo_state_before" "$(repo_snapshot)"
check "no nested skill dir in repo" no "$([ -e "$REPO_DIR/skill/pi-pilot/pi-pilot" ] && echo yes || echo no)"
check "skills dir has only the skill" pi-pilot "$(ls "$H/.claude/skills")"
check "backups are unique" 4 "$(ls "$H/.pi-pilot/backups" | grep -c '^skills-pi-pilot\.')"

echo "== settings.json edge cases"
new_home
echo '{"permissions":"oops"}' > "$H/.claude/settings.json"
inst
check "bad shape warns" yes "$(grep -q 'unexpected shape' "$WORK/last.log" && echo yes || echo no)"
check "bad shape left unchanged" '{"permissions":"oops"}' "$(jq -c . "$H/.claude/settings.json")"
: > "$H/.claude/settings.json"
inst
check "empty settings initialized" '["~/.pi-pilot"]' "$(jq -c .permissions.additionalDirectories "$H/.claude/settings.json")"
mkdir -p "$H/dot"; echo '{"a":1}' > "$H/dot/s.json"; chmod 600 "$H/dot/s.json"
rm "$H/.claude/settings.json"; ln -s "$H/dot/s.json" "$H/.claude/settings.json"
inst
check "symlinked settings stays a link" yes "$([ -L "$H/.claude/settings.json" ] && echo yes || echo no)"
check "symlink target updated" '["~/.pi-pilot"]' "$(jq -c .permissions.additionalDirectories "$H/dot/s.json")"
check "symlink target mode kept" 600 "$(stat -c %a "$H/dot/s.json" 2>/dev/null || stat -f %Lp "$H/dot/s.json")"

echo "== auth.json edge cases"
new_home
echo '[1,2]' > "$H/.pi/agent/auth.json"
inst
check "non-object auth left unchanged" '[1,2]' "$(jq -c . "$H/.pi/agent/auth.json")"
echo '{"opencode-go":{"type":"api_key","key":"literal"}}' > "$H/.pi/agent/auth.json"
HOME="$H" SHELL=/bin/zsh PATH="$BASE_PATH" "$REPO_DIR/install.sh" >"$WORK/last.log" 2>&1
check "existing key kept when Keychain unavailable" literal "$(jq -r '.["opencode-go"].key' "$H/.pi/agent/auth.json")"
inst --skip-auth
check "--skip-auth leaves key" literal "$(jq -r '.["opencode-go"].key' "$H/.pi/agent/auth.json")"
check "no plaintext key backup" 0 "$(find "$H" -name 'auth.json.bak*' | wc -l | tr -d ' ')"

echo "== uninstall"
inst --uninstall
check "launcher removed" no "$([ -e "$H/.local/bin/pi-pilot" ] && echo yes || echo no)"
check "skill removed" no "$([ -e "$H/.claude/skills/pi-pilot" ] && echo yes || echo no)"
check "settings untouched by uninstall" '["~/.pi-pilot"]' "$(jq -c .permissions.additionalDirectories "$H/.claude/settings.json")"

echo "== SessionStart hook and install.env"
ours='[.hooks.SessionStart[]?.hooks[]? | select((.command // "") | contains("pi-pilot hook session-start"))]'
new_home
echo '{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"other-hook"}]}],"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"x"}]}]}}' > "$H/.claude/settings.json"
inst; check "hook install exit 0" 0 "$?"
S="$H/.claude/settings.json"
check "hook command" "$H/.local/bin/pi-pilot hook session-start" "$(jq -r "$ours[0].command" "$S")"
check "hook timeout" 20 "$(jq -r "$ours[0].timeout" "$S")"
check "other SessionStart hook kept" other-hook "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$S")"
check "PreToolUse kept" x "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$S")"
check "permissions still added" '["~/.pi-pilot"]' "$(jq -c .permissions.additionalDirectories "$S")"
inst
check "hook not duplicated" 1 "$(jq "$ours | length" "$S")"
check "install.env repo" "REPO_DIR=$REPO_DIR" "$(sed -n 1p "$H/.pi-pilot/install.env")"
check "install.env mode" "MODE=symlink" "$(sed -n 2p "$H/.pi-pilot/install.env")"
inst --uninstall; check "uninstall exit 0" 0 "$?"
check "uninstall removes our hook" 0 "$(jq "$ours | length" "$S")"
check "uninstall keeps other hook" other-hook "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$S")"
check "uninstall removes install.env" no "$([ -e "$H/.pi-pilot/install.env" ] && echo yes || echo no)"

new_home
inst; S="$H/.claude/settings.json"
check "fresh settings gets hook" 1 "$(jq "$ours | length" "$S")"
inst --uninstall
check "uninstall drops empty hooks object" null "$(jq -c .hooks "$S")"

new_home
inst --skip-hook
check "skip-hook leaves hooks absent" null "$(jq -c .hooks "$H/.claude/settings.json")"

new_home
echo '{"hooks":{"SessionStart":{"bad":1}}}' > "$H/.claude/settings.json"
inst; check "bad hooks shape still exits 0" 0 "$?"
check "bad hooks shape untouched" '{"bad":1}' "$(jq -c .hooks.SessionStart "$H/.claude/settings.json")"

new_home
inst --dry-run
check "dry-run writes no install.env" no "$([ -e "$H/.pi-pilot/install.env" ] && echo yes || echo no)"

echo "== post-update"
new_home
inst --post-update; check "post-update exit 0" 0 "$?"
check "post-update links launcher" "$REPO_DIR/bin/pi-pilot" "$(readlink "$H/.local/bin/pi-pilot")"
check "post-update registers hook" 1 "$(jq "$ours | length" "$H/.claude/settings.json")"
check "post-update skips auth" no "$([ -e "$H/.pi/agent/auth.json" ] && echo yes || echo no)"
inst --post-update
check "post-update idempotent" 1 "$(jq "$ours | length" "$H/.claude/settings.json")"
new_home
inst --copy; inst --post-update
check "post-update keeps copy mode" "MODE=copy" "$(sed -n 2p "$H/.pi-pilot/install.env")"
check "post-update keeps the copy" no "$([ -L "$H/.local/bin/pi-pilot" ] && echo yes || echo no)"

echo
echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
