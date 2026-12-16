#!/bin/bash
# install.sh — install the pi-pilot tooling (Claude Code → Pi workers) for the current user.
#
# Idempotent: safe to re-run after `git pull`. Never deletes existing files; anything it
# replaces is moved aside to <path>.bak.<timestamp>. Compatible with macOS /bin/bash 3.2
# and Linux bash (bash 4+).

set -u -o pipefail

REPO_DIR=$(cd "$(dirname "$0")" && pwd -P)
BIN_DIR="${PI_PILOT_BIN_DIR:-$HOME/.local/bin}"
CLAUDE_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
PI_AGENT_DIR="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}"
PI_PILOT_HOME="${PI_PILOT_HOME:-$HOME/.pi-pilot}"
KEYCHAIN_SERVICE="${PI_PILOT_KEYCHAIN_SERVICE:-opencode-go}"
PROVIDER="opencode-go"
TS=$(date +%Y%m%d-%H%M%S)

DRY_RUN=0
MODE=symlink
SKIP_AUTH=0
SKIP_PATH=0
SKIP_HOOK=0
UNINSTALL=0
POST_UPDATE=0
COPY_FLAG=0

usage() {
  cat <<EOF
Usage: ./install.sh [--copy] [--dry-run] [--skip-auth] [--skip-path] [--skip-hook] [--uninstall] [--post-update]

Installs:
  $BIN_DIR/pi-pilot                  launcher (symlink to this repo; --copy to copy)
  $CLAUDE_DIR/skills/pi-pilot        Claude Code skill (symlink; --copy to copy)
  $PI_PILOT_HOME/{worktrees,tasks,logs,drafts,tmp}
  $CLAUDE_DIR/settings.json          adds $PI_PILOT_HOME to permissions.additionalDirectories
  $CLAUDE_DIR/settings.json          SessionStart hook: '$BIN_DIR/pi-pilot hook session-start' (auto-update + delegation reminder)
  $PI_PILOT_HOME/install.env       clone path and install mode, read by 'pi-pilot update'
  $PI_AGENT_DIR/auth.json            $PROVIDER key read from macOS Keychain (service '$KEYCHAIN_SERVICE')
  shell rc                           adds $BIN_DIR to PATH if missing

Options:
  --copy        copy files instead of symlinking (updates then require re-running install.sh)
  --dry-run     print what would change, change nothing
  --skip-auth   do not touch Pi's auth.json
  --skip-path   do not touch the shell rc file
  --skip-hook   do not register the SessionStart hook
  --uninstall   remove the launcher and skill links/copies, the SessionStart hook, and install.env
                (permissions, auth.json, and the rest of ~/.pi-pilot are left untouched)
  --post-update   non-interactive step run by 'pi-pilot update' (implies --skip-auth --skip-path; keeps the recorded install mode)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --copy) MODE=copy; COPY_FLAG=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --skip-auth) SKIP_AUTH=1 ;;
    --skip-path) SKIP_PATH=1 ;;
    --skip-hook) SKIP_HOOK=1 ;;
    --uninstall) UNINSTALL=1 ;;
    --post-update) POST_UPDATE=1; SKIP_AUTH=1; SKIP_PATH=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 64 ;;
  esac
  shift
done

case "$KEYCHAIN_SERVICE" in
  ''|*[!A-Za-z0-9._-]*) echo "invalid PI_PILOT_KEYCHAIN_SERVICE '$KEYCHAIN_SERVICE' (letters, digits, . _ -)" >&2; exit 64 ;;
esac

say() { printf '%s\n' "$*"; }
ok() { printf '  ✓ %s\n' "$*"; }
act() { printf '  → %s\n' "$*"; }
warn() { printf '  ! %s\n' "$*" >&2; WARNINGS=$((WARNINGS + 1)); }
WARNINGS=0

run() {
  if [ "$DRY_RUN" -eq 1 ]; then printf '    [dry-run] %s\n' "$*"; return 0; fi
  "$@"
}

have() { command -v "$1" >/dev/null 2>&1; }

# Displays a path with $HOME abbreviated to ~ (the form Claude Code settings use).
tilde() { case "$1" in "$HOME"/*) printf '~/%s' "${1#"$HOME"/}" ;; *) printf '%s' "$1" ;; esac; }

# The target must not exist: `mv` into an existing directory (or a symlink to one, such as
# a previously backed-up link into this repo) would move the item *inside* it.
backup() { # path
  local name target n=1
  name="$(basename "$(dirname "$1")")-$(basename "$1")"
  target="$PI_PILOT_HOME/backups/$name.$TS"
  while [ -e "$target" ] || [ -L "$target" ]; do
    target="$PI_PILOT_HOME/backups/$name.$TS.$n"; n=$((n + 1))
  done
  act "backing up $(tilde "$1") → $(tilde "$target")"
  run mkdir -p "$PI_PILOT_HOME/backups"
  run mv "$1" "$target"
  if [ "$DRY_RUN" -eq 0 ] && { [ -e "$1" ] || [ -L "$1" ]; }; then
    echo "  ! could not move $(tilde "$1") aside; aborting before overwriting it" >&2
    exit 1
  fi
}

# True if DEST is an unmodified copy of SRC (same type: file vs directory).
same_copy() { # src dest
  [ ! -L "$2" ] || return 1
  if [ -d "$1" ]; then [ -d "$2" ]; else [ -f "$2" ]; fi || return 1
  diff -rq "$1" "$2" >/dev/null 2>&1
}

# Writes TMP's content through DEST (keeps DEST's symlink and mode), then removes TMP.
write_through() { # tmp dest
  cat "$1" > "$2" && rm -f "$1"
}

# Installs SRC at DEST as a symlink (default) or a copy, backing up anything else there.
install_item() { # src dest
  local src="$1" dest="$2"
  if [ "$MODE" = symlink ] && [ -L "$dest" ] && [ "$(readlink "$dest")" = "$src" ]; then
    ok "$(tilde "$dest") already links to this repo"
    return 0
  fi
  if [ "$MODE" = copy ] && same_copy "$src" "$dest"; then
    ok "$(tilde "$dest") already up to date"
    return 0
  fi
  run mkdir -p "$(dirname "$dest")"
  if [ -e "$dest" ] || [ -L "$dest" ]; then backup "$dest"; fi
  if [ "$MODE" = symlink ]; then
    act "linking $(tilde "$dest") → $(tilde "$src")"
    run ln -s "$src" "$dest"
  else
    act "copying $(tilde "$src") → $(tilde "$dest")"
    run cp -R "$src" "$dest"
  fi
}

uninstall_item() { # src dest
  local src="$1" dest="$2"
  if [ -L "$dest" ] && [ "$(readlink "$dest")" = "$src" ]; then
    act "removing link $(tilde "$dest")"
    run rm "$dest"
  elif same_copy "$src" "$dest"; then
    act "removing copy $(tilde "$dest")"
    run rm -r "$dest"
  elif [ -e "$dest" ] || [ -L "$dest" ]; then
    warn "$(tilde "$dest") was not installed from this repo, or differs from it (e.g. a --copy install before 'git pull'); left in place"
  else
    ok "$(tilde "$dest") not present"
  fi
}

settings="$CLAUDE_DIR/settings.json"
HOOK_NEW="pi-pilot hook session-start"
HOOK_MS='["pi-pilot hook session-start"]'
HOOK_CMD="$BIN_DIR/pi-pilot hook session-start"

# True if settings.json has a hooks shape we can edit safely.
settings_hooks_ok() {
  jq -e 'type == "object"
    and ((.hooks // {}) | type == "object")
    and ((.hooks.SessionStart // []) | type == "array")
    and ((.permissions // {}) | type == "object")
    and ((.permissions.additionalDirectories // []) | type == "array")' "$settings" >/dev/null 2>&1
}

hook_count() { # needle; SessionStart hook commands containing it
  jq --arg m "$1" '[.hooks.SessionStart[]?.hooks[]?.command? // empty | strings | select(contains($m))] | length' \
    "$settings" 2>/dev/null || echo 0
}

# Applies a jq filter to settings.json: one backup per run, written through symlinks.
edit_settings() { # description filter [jq args...]
  local desc="$1" filter="$2" tmp
  shift 2
  act "$desc (backup: $(tilde "$settings").bak.$TS)"
  [ "$DRY_RUN" -eq 0 ] || return 0
  tmp="$CLAUDE_DIR/.settings.json.tmp.$$"
  if { [ -e "$settings.bak.$TS" ] || cp -p "$settings" "$settings.bak.$TS"; } \
    && jq "$@" "$filter" "$settings" > "$tmp" && [ -s "$tmp" ] && write_through "$tmp" "$settings"; then
    return 0
  fi
  rm -f "$tmp"
  warn "failed to update $(tilde "$settings") (unchanged; backup at $(tilde "$settings").bak.$TS)"
  return 1
}

HOOK_ADD='.hooks = (.hooks // {})
  | .hooks.SessionStart = ((.hooks.SessionStart // []) + [{hooks: [{type: "command", command: $c, timeout: 20}]}])'
HOOK_DEL='.hooks.SessionStart |= map((.hooks |= ((. // []) | map(select(((.command // "") as $c | [$ms[] | . as $m | $c | contains($m)] | any) | not))))
    | select((.hooks | length) > 0))
  | if (.hooks.SessionStart | length) == 0 then del(.hooks.SessionStart) else . end
  | if (.hooks | length) == 0 then del(.hooks) else . end'

# ---------------------------------------------------------------- uninstall

if [ "$UNINSTALL" -eq 1 ]; then
  say "Uninstalling pi-pilot"
  uninstall_item "$REPO_DIR/bin/pi-pilot" "$BIN_DIR/pi-pilot"
  uninstall_item "$REPO_DIR/skill/pi-pilot" "$CLAUDE_DIR/skills/pi-pilot"
  if [ -f "$settings" ] && settings_hooks_ok \
    && [ "$(hook_count "$HOOK_NEW")" -gt 0 ]; then
    edit_settings "removing SessionStart hook" "$HOOK_DEL" --argjson ms "$HOOK_MS"
  else
    ok "no SessionStart hook to remove"
  fi
  if [ -f "$PI_PILOT_HOME/install.env" ]; then act "removing $(tilde "$PI_PILOT_HOME/install.env")"; run rm -f "$PI_PILOT_HOME/install.env"; fi
  say "Left untouched: permissions in $(tilde "$settings"), $(tilde "$PI_AGENT_DIR/auth.json"), the rest of $(tilde "$PI_PILOT_HOME")"
  exit 0
fi

# ---------------------------------------------------------------- prerequisites

say "Checking prerequisites"
missing=0
for cmd in git jq perl; do
  if have "$cmd"; then ok "$cmd"; else warn "$cmd not found (required)"; missing=1; fi
done
if have git; then
  gv=$(git --version | awk '{print $3}')
  case "$gv" in
    1.*|2.[0-9].*|2.[12][0-9].*|2.30.*) warn "git $gv is too old (need ≥ 2.31 for --path-format)"; missing=1 ;;
    *) ok "git $gv" ;;
  esac
fi
if have pi; then ok "pi $(pi --version 2>/dev/null)"; else warn "pi not found — install Pi (pi.dev) before spawning workers"; fi
if have tmux; then ok "tmux (optional, for --tmux)"; else warn "tmux not found (optional, needed only for --tmux)"; fi
[ "$missing" -eq 0 ] || { say "Install the required tools and re-run."; exit 65; }

# ---------------------------------------------------------------- state directory

if [ "$POST_UPDATE" -eq 1 ] && [ "$COPY_FLAG" -eq 0 ] \
  && [ "$(sed -n 's/^MODE=//p' "$PI_PILOT_HOME/install.env" 2>/dev/null | head -n 1)" = copy ]; then
  MODE=copy
fi

# ---------------------------------------------------------------- files

say "Installing launcher and skill ($MODE)"
[ -x "$REPO_DIR/bin/pi-pilot" ] || run chmod +x "$REPO_DIR/bin/pi-pilot"
install_item "$REPO_DIR/bin/pi-pilot" "$BIN_DIR/pi-pilot"
install_item "$REPO_DIR/skill/pi-pilot" "$CLAUDE_DIR/skills/pi-pilot"

act "recording install in $(tilde "$PI_PILOT_HOME/install.env")"
if [ "$DRY_RUN" -eq 0 ]; then
  { mkdir -p "$PI_PILOT_HOME" && printf 'REPO_DIR=%s\nMODE=%s\n' "$REPO_DIR" "$MODE" > "$PI_PILOT_HOME/install.env"; } \
    || warn "could not write $(tilde "$PI_PILOT_HOME/install.env"); 'pi-pilot update' may not find the clone"
fi

say "Creating worker state directories"
for d in worktrees tasks logs drafts tmp; do
  if [ -d "$PI_PILOT_HOME/$d" ]; then ok "$(tilde "$PI_PILOT_HOME/$d")"; else act "mkdir $(tilde "$PI_PILOT_HOME/$d")"; run mkdir -p "$PI_PILOT_HOME/$d"; fi
done

# ---------------------------------------------------------------- Claude Code settings

say "Configuring Claude Code permissions"
settings="$CLAUDE_DIR/settings.json"
workers_dir=$(tilde "$PI_PILOT_HOME")
settings_manual="add \"$workers_dir\" to permissions.additionalDirectories manually"
if [ ! -e "$settings" ] || { [ -f "$settings" ] && [ ! -s "$settings" ]; }; then
  act "writing $(tilde "$settings") with additionalDirectories [$workers_dir]"
  if [ "$DRY_RUN" -eq 0 ]; then
    mkdir -p "$CLAUDE_DIR"
    jq -n --arg d "$workers_dir" '{permissions: {additionalDirectories: [$d]}}' > "$settings" \
      || warn "could not write $(tilde "$settings"); $settings_manual"
  fi
elif ! jq -e 'type == "object"
      and ((.permissions // {}) | type == "object")
      and ((.permissions.additionalDirectories // []) | type == "array")' "$settings" >/dev/null 2>&1; then
  warn "$(tilde "$settings") is not valid JSON or has an unexpected shape; skipped. Please $settings_manual"
elif jq -e --arg d "$workers_dir" --arg a "$PI_PILOT_HOME" \
    '(.permissions.additionalDirectories // []) | index($d) or index($a)' "$settings" >/dev/null; then
  ok "$workers_dir already in permissions.additionalDirectories"
else
  act "adding $workers_dir to permissions.additionalDirectories (backup: $(tilde "$settings").bak.$TS)"
  if [ "$DRY_RUN" -eq 0 ]; then
    tmp="$CLAUDE_DIR/.settings.json.tmp.$$"
    if cp -p "$settings" "$settings.bak.$TS" \
      && jq --arg d "$workers_dir" '.permissions.additionalDirectories = ((.permissions.additionalDirectories // []) + [$d])' \
        "$settings" > "$tmp" && [ -s "$tmp" ] && write_through "$tmp" "$settings"; then
      :
    else
      rm -f "$tmp"
      warn "failed to update $(tilde "$settings") (unchanged; backup at $(tilde "$settings").bak.$TS). Please $settings_manual"
    fi
  fi
fi
if [ -f "$settings" ] && jq -e '.sandbox.enabled == true' "$settings" >/dev/null 2>&1; then
  warn "Claude Code sandbox is enabled: verify 'pi-pilot spawn' can write to $workers_dir from a repo session"
fi

# ---------------------------------------------------------------- SessionStart hook

say "Registering SessionStart hook (auto-update and delegation reminder)"
if [ "$SKIP_HOOK" -eq 1 ]; then
  ok "skipped (--skip-hook)"
elif [ ! -f "$settings" ]; then
  if [ "$DRY_RUN" -eq 1 ]; then act "would add '$HOOK_CMD' to $(tilde "$settings")"
  else warn "$(tilde "$settings") missing; add a SessionStart hook running '$HOOK_CMD' manually"; fi
elif ! settings_hooks_ok; then
  warn "$(tilde "$settings") has an unexpected hooks shape; skipped. Add a SessionStart hook running '$HOOK_CMD' manually"
elif [ "$(hook_count "$HOOK_NEW")" -eq 1 ]; then
  ok "SessionStart hook already registered"
elif [ "$(hook_count "$HOOK_NEW")" -gt 1 ]; then
  edit_settings "replacing SessionStart hook with '$HOOK_CMD'" "$HOOK_DEL | $HOOK_ADD" --argjson ms "$HOOK_MS" --arg c "$HOOK_CMD"
else
  edit_settings "adding SessionStart hook '$HOOK_CMD'" "$HOOK_ADD" --arg c "$HOOK_CMD"
fi

# ---------------------------------------------------------------- Pi auth

say "Configuring Pi credentials for $PROVIDER"
if [ "$SKIP_AUTH" -eq 1 ]; then
  ok "skipped (--skip-auth)"
elif ! have security; then
  warn "macOS Keychain ('security') not available; configure $PROVIDER credentials for Pi manually — on Linux/WSL Pi reads the key from $PI_AGENT_DIR/auth.json (see README)"
else
  key_cmd="!security find-generic-password -ws '$KEYCHAIN_SERVICE'"
  auth="$PI_AGENT_DIR/auth.json"
  keychain_ok=0
  security find-generic-password -s "$KEYCHAIN_SERVICE" >/dev/null 2>&1 && keychain_ok=1
  current=""
  [ -f "$auth" ] && current=$(jq -r --arg p "$PROVIDER" '.[$p].key // empty' "$auth" 2>/dev/null)

  if [ "$keychain_ok" -eq 0 ]; then
    warn "Keychain item '$KEYCHAIN_SERVICE' not found. Store your OpenCode Go API key with:"
    printf "      security add-generic-password -U -a \"\$USER\" -s %s -w\n" "$KEYCHAIN_SERVICE" >&2
  fi

  if [ "$current" = "$key_cmd" ]; then
    ok "auth.json already reads the key from Keychain"
  elif [ -n "$current" ] && [ "$keychain_ok" -eq 0 ]; then
    warn "auth.json has an existing $PROVIDER key and the Keychain item is missing; left unchanged to avoid breaking Pi"
  elif [ -s "$auth" ] && ! jq -e --arg p "$PROVIDER" \
      'type == "object" and ((.[$p] // {}) | type == "object")' "$auth" >/dev/null 2>&1; then
    warn "$(tilde "$auth") is not valid JSON or has an unexpected shape; skipped"
  else
    if [ -n "$current" ]; then
      act "replacing the stored $PROVIDER key in auth.json with the Keychain command (the old value is not kept anywhere)"
    else
      act "adding $PROVIDER entry to $(tilde "$auth") (other providers preserved)"
    fi
    if [ "$DRY_RUN" -eq 0 ]; then
      mkdir -p "$PI_AGENT_DIR" && chmod 700 "$PI_AGENT_DIR" 2>/dev/null
      tmp="$PI_AGENT_DIR/.auth.json.tmp.$$"
      if ( umask 077
           if [ -s "$auth" ]; then
             jq --arg p "$PROVIDER" --arg k "$key_cmd" '.[$p] = ((.[$p] // {}) + {type: "api_key", key: $k})' "$auth"
           else
             jq -n --arg p "$PROVIDER" --arg k "$key_cmd" '{($p): {type: "api_key", key: $k}}'
           fi > "$tmp" ) && [ -s "$tmp" ] \
         && ( umask 077; write_through "$tmp" "$auth" ) && chmod 600 "$auth"; then
        :
      else
        rm -f "$tmp"
        warn "failed to update $(tilde "$auth"); left unchanged"
      fi
    fi
  fi

  if have pi && [ "$DRY_RUN" -eq 0 ]; then
    status=$(pi auth check --provider "$PROVIDER" 2>/dev/null)
    case "$status" in
      ready) ok "pi auth check --provider $PROVIDER: ready (configured; validity is confirmed on the first run)" ;;
      not_ready|invalid) warn "pi auth check --provider $PROVIDER: $status" ;;
      *) warn "pi auth check --provider $PROVIDER: unexpected result" ;;
    esac
  fi
fi

# ---------------------------------------------------------------- PATH

say "Checking PATH"
case ":$PATH:" in
  *":$BIN_DIR:"*) ok "$(tilde "$BIN_DIR") is on PATH" ;;
  *)
    rc=""
    case "${SHELL:-}" in
      */zsh) rc="$HOME/.zshrc" ;;
      */bash)
        # Use whichever login file bash reads first; creating .bash_profile would shadow .profile.
        rc="$HOME/.bash_profile"
        for f in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
          [ -f "$f" ] && { rc="$f"; break; }
        done
        ;;
    esac
    path_expr="$BIN_DIR"
    case "$BIN_DIR" in "$HOME"/*) path_expr="\$HOME/${BIN_DIR#"$HOME"/}" ;; esac
    line="export PATH=\"$path_expr:\$PATH\"  # pi-pilot"
    if [ "$SKIP_PATH" -eq 1 ] || [ -z "$rc" ]; then
      warn "$(tilde "$BIN_DIR") is not on PATH; add: $line"
    elif [ -f "$rc" ] && { grep -qF '# pi-pilot' "$rc" || grep -qF "$BIN_DIR" "$rc" \
        || grep -qF "$path_expr" "$rc" || grep -qF "$(tilde "$BIN_DIR")" "$rc"; }; then
      ok "$(tilde "$rc") already references $(tilde "$BIN_DIR") (open a new shell)"
    else
      act "appending PATH entry to $(tilde "$rc")"
      [ "$DRY_RUN" -eq 1 ] || printf '\n%s\n' "$line" >> "$rc"
    fi
    ;;
esac

# ---------------------------------------------------------------- done

say ""
if [ "$DRY_RUN" -eq 1 ]; then
  say "Dry run complete; nothing was changed."
elif [ "$WARNINGS" -gt 0 ]; then
  say "Installed with $WARNINGS warning(s) — review the '!' lines above."
else
  say "Installed. Try: pi-pilot --help"
fi
