#!/bin/bash
# One-line installer: clones the latest pi-pilot release and runs its install.sh.
#
#   curl -fsSL https://raw.githubusercontent.com/t4l-corps/pi-pilot/main/get.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/t4l-corps/pi-pilot/main/get.sh | bash -s -- --skip-auth
#
# Arguments go to install.sh. PI_PILOT_INSTALL_DIR sets the clone path.

set -u

# Global, not local to main: the EXIT trap runs after main has returned.
tmp=""
trap '[ -z "$tmp" ] || rm -rf "$tmp"' EXIT

die() { printf 'pi-pilot: error: %s\n' "$*" >&2; exit 65; }

# Everything runs from main, called on the last line: a partial download runs nothing.
main() {
  local url dir tag cmd arg dry=0 uninstall=0
  url="${PI_PILOT_REPO_URL:-https://github.com/t4l-corps/pi-pilot.git}"
  dir="${PI_PILOT_INSTALL_DIR:-$HOME/.local/share/pi-pilot}"
  case "$dir" in /*) ;; *) die "PI_PILOT_INSTALL_DIR must be an absolute path: $dir" ;; esac
  for arg in "$@"; do
    case "$arg" in --dry-run) dry=1 ;; --uninstall) uninstall=1 ;; esac
  done
  for cmd in git jq perl; do
    command -v "$cmd" >/dev/null 2>&1 || die "$cmd is required; install it and run this again"
  done

  if [ -e "$dir" ]; then
    { [ -e "$dir/.git" ] && [ -f "$dir/VERSION" ] && [ -x "$dir/install.sh" ] && [ -x "$dir/bin/pi-pilot" ]; } \
      || die "$dir exists and is not a pi-pilot clone; move it or set PI_PILOT_INSTALL_DIR"
    if [ "$dry" -eq 0 ] && [ "$uninstall" -eq 0 ]; then
      printf 'Updating the clone in %s\n' "$dir"
      PI_PILOT_REPO_DIR="$dir" "$dir/bin/pi-pilot" update </dev/null \
        || printf 'pi-pilot: warning: not updated; installing the version already in %s\n' "$dir" >&2
    fi
  elif [ "$uninstall" -eq 1 ]; then
    die "no pi-pilot clone in $dir"
  elif [ "$dry" -eq 1 ]; then
    printf 'Dry run: would clone the latest release of %s into %s and run install.sh\n' "$url" "$dir"
    return 0
  else
    printf 'Cloning pi-pilot into %s\n' "$dir"
    mkdir -p "$(dirname "$dir")" || die "cannot create $(dirname "$dir")"
    tmp=$(mktemp -d "$dir.tmp.XXXXXX") || die "cannot write in $(dirname "$dir")"
    git clone --quiet --branch main "$url" "$tmp/clone" </dev/null || die "could not clone $url"
    tag=$(git -C "$tmp/clone" tag -l 'v*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1)
    [ -n "$tag" ] || die "no release found in $url"
    # main may be ahead of the latest release; install the release and stay on main.
    git -C "$tmp/clone" reset --quiet --hard "$tag" || die "could not check out $tag"
    mv "$tmp/clone" "$dir" || die "could not create $dir"
  fi

  "$dir/install.sh" "$@" </dev/null
}

main "$@"
