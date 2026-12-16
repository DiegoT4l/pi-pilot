#!/bin/bash
# pi-pilot model catalog, policy, budgets, and failover library.
# Sourced by bin/pi-pilot and by tests. bash 3.2-compatible.

# Expected from caller: PI_PILOT_HOME, STATE_DIR, PROG, die, usage_die, info,
# pw_repo_dir, NOTICE_INTERVAL.

# ---------------------------------------------------------------- helpers

_file_age() {
  local m
  m=$(stat -c %Y "$1" 2>/dev/null) || m=$(stat -f %m "$1" 2>/dev/null) || { echo 999999; return; }
  echo $(( $(date +%s) - m ))
}

_date_to_epoch() {
  local d="$1" e
  e=$(date -d "$d 00:00:00" +%s 2>/dev/null) || e=$(date -j -f "%Y-%m-%d %H:%M:%S" "$d 00:00:00" +%s 2>/dev/null) || e=""
  echo "$e"
}

# ---------------------------------------------------------------- policy

policy_file() {
  if [ -f "$PI_PILOT_HOME/models.conf" ]; then
    echo "$PI_PILOT_HOME/models.conf"
  else
    local repo
    repo=$(pw_repo_dir) || die "cannot locate the pi-pilot clone (needed for models.default.conf)"
    echo "$repo/models.default.conf"
  fi
}

# Policy file rules first, then the tiers generated from Pi's connected providers
# (see _auto_tier_rules), so a rule the user wrote always wins.
_policy_rules() {
  local f auto="$STATE_DIR/auto-tiers"
  f=$(policy_file)
  if [ -f "$f" ]; then sed 's/#.*//' "$f" | awk 'NF'; fi
  if [ "${_POLICY_FILE_ONLY:-0}" != 1 ] && [ -f "$auto" ]; then cat "$auto"; fi
}

auto_tiers_enabled() {
  ! _POLICY_FILE_ONLY=1 _policy_rules | awk '$1=="auto-tiers" && $2=="off" {f=1} END {exit !f}'
}

_is_auto_tier() { # provider/model
  [ -f "$STATE_DIR/auto-tiers" ] && awk -v m="$1" '$2==m {f=1} END {exit !f}' "$STATE_DIR/auto-tiers"
}

_policy_remove() {
  local rule="$1" key="$2" f tmp
  f=$(policy_file)
  tmp=$(mktemp "$(dirname "$f")/.pi-pilot-policy.XXXXXX")
  awk -v r="$rule" -v k="$key" '
    { n=split($0,a,/[ \t]+/); if (a[1]==r && a[2]==k) next; print }
  ' "$f" > "$tmp" && cat "$tmp" > "$f" && rm -f "$tmp"
}

extension_source_valid() { # source; accepts existing absolute paths, npm:<spec>, git:<spec>, or builtin:<name>
  local source="$1"
  case "$source" in
    /*)
      case "$source" in *[[:space:]]*) usage_die "invalid extension source '$source'; accepted forms: an existing absolute file or directory (no whitespace), npm:<spec>, git:<spec>, or builtin:<name> (non-empty, no whitespace)" ;; esac
      [ -f "$source" ] || [ -d "$source" ] || die "extension source not found: $source"
      ;;
    npm:*|git:*|builtin:*)
      case "$source" in *[[:space:]]*) usage_die "invalid extension source '$source'; accepted forms: an existing absolute file or directory (no whitespace), npm:<spec>, git:<spec>, or builtin:<name> (non-empty, no whitespace)" ;; esac
      [ -n "${source#*:}" ] || usage_die "invalid extension source '$source'; accepted forms: an existing absolute file or directory (no whitespace), npm:<spec>, git:<spec>, or builtin:<name> (non-empty, no whitespace)"
      ;;
    *) usage_die "invalid extension source '$source'; accepted forms: an existing absolute file or directory (no whitespace), npm:<spec>, git:<spec>, or builtin:<name> (non-empty, no whitespace)" ;;
  esac
}

# extension <provider> <source> [<auth-provider>]: the provider comes from a Pi extension.
# Workers load only that source on top of --no-extensions; its credentials are
# checked on <auth-provider> (default: the provider itself).
policy_extension_path() { # provider
  local rule prov path rest
  while read -r rule prov path rest; do
    [ "$rule" = extension ] && [ "$prov" = "$1" ] && { printf '%s\n' "$path"; return 0; }
  done < <(_policy_rules)
  return 1
}

# Extensions loaded into every worker, whatever its provider (`worker-extension <source>` rules).
policy_worker_extensions() {
  local rule src rest
  while read -r rule src rest; do
    [ "$rule" = worker-extension ] && [ -n "$src" ] && printf '%s\n' "$src"
  done < <(_policy_rules)
  return 0
}

policy_auth_provider() { # provider -> provider whose credentials `pi auth check` sees
  local rule prov path auth rest
  while read -r rule prov path auth rest; do
    if [ "$rule" = extension ] && [ "$prov" = "$1" ]; then
      printf '%s\n' "${auth:-$prov}"; return 0
    fi
  done < <(_policy_rules)
  printf '%s\n' "$1"
}

# ZDR allowlist: PI_PILOT_ZDR_MODELS plus `zdr <provider/model[@YYYY-MM-DD]>` policy rules.
zdr_models() {
  local rule pm rest out="${PI_PILOT_ZDR_MODELS:-}"
  while read -r rule pm rest; do
    [ "$rule" = zdr ] && out="$out $pm"
  done < <(_policy_rules)
  printf '%s\n' "$out"
}

# ZDR repositories: PI_PILOT_ZDR_REPOS plus `zdr-repo <substring>` policy rules.
zdr_repos() {
  local rule name rest out="${PI_PILOT_ZDR_REPOS:-}"
  while read -r rule name rest; do
    [ "$rule" = zdr-repo ] && out="$out $name"
  done < <(_policy_rules)
  printf '%s\n' "$out"
}

_policy_has_budget() {
  local p="$1" rule prov spec
  while read -r rule prov spec; do
    [ "$rule" = budget ] && [ "$prov" = "$p" ] && return 0
  done < <(_policy_rules)
  return 1
}

# A block rule wins over every tier rule and approval, wherever it is in the file:
# `models set block` appends it after rules that may already match the model.
_policy_blocks() { # provider/model
  local pm="$1" rule pat rest
  case "$pm" in */muse-spark-*) return 0 ;; esac
  while read -r rule pat rest; do
    [ "$rule" = block ] || continue
    case "$pm" in $pat) return 0 ;; esac
  done < <(_policy_rules)
  return 1
}

_policy_has_approve_free() {
  local pm="$1" rule pat rest
  while read -r rule pat rest; do
    [ "$rule" = approve-free ] && [ "$pat" = "$pm" ] && return 0
  done < <(_policy_rules)
  return 1
}

_policy_budget_spec() {
  local p="$1" rule prov spec
  while read -r rule prov spec; do
    if [ "$rule" = budget ] && [ "$prov" = "$p" ]; then
      printf '%s' "$spec"
      return 0
    fi
  done < <(_policy_rules)
  return 1
}

_policy_failover_mode() {
  local tier="$1" rule t val
  while read -r rule t val; do
    [ "$rule" = failover ] && [ "$t" = "$tier" ] && { printf '%s' "$val"; return 0; }
  done < <(_policy_rules)
  echo auto
}

policy_prefer_local() { # tier -> always|off|margin <N>; tier rule beats all rule
  local tier="$1" rule t val all=""
  while read -r rule t val; do
    [ "$rule" = prefer-local ] || continue
    if [ "$t" = "$tier" ]; then printf '%s\n' "$val"; return 0; fi
    if [ "$t" = all ]; then all="$val"; fi
  done < <(_policy_rules)
  printf '%s\n' "${all:-margin 200}"
}

policy_elo() { # key -> integer, or nothing + rc 1 for unknown key
  local d rule key val
  case "$1" in
    k-new) d=32 ;;
    k) d=16 ;;
    provisional-games) d=10 ;;
    min-games) d=5 ;;
    cost-margin) d=50 ;;
    *) return 1 ;;
  esac
  while read -r rule key val; do
    [ "$rule" = elo ] && [ "$key" = "$1" ] && { printf '%s' "$val"; return 0; }
  done < <(_policy_rules)
  echo "$d"
}

_policy_tier_rules_ordered() {
  _policy_rules | awk '$1=="tier" {print}'
}

# ---------------------------------------------------------------- locality

provider_is_local() {
  local p="$1" rule prov val
  while read -r rule prov val; do
    if [ "$rule" = local ] && [ "$prov" = "$p" ] && [ "$val" != off ]; then
      return 0
    fi
  done < <(_policy_rules)
  local mf
  mf="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/models.json"
  if [ -f "$mf" ]; then
    local url host
    url=$(jq -r --arg p "$p" '.providers[$p].baseUrl // empty' "$mf" 2>/dev/null)
    if [ -n "$url" ]; then
      host=$(printf '%s' "$url" | sed -e 's|^[^:]*://||' -e 's|/.*||' -e 's|:.*||')
      case "$host" in
        localhost|::1|127.*) return 0 ;;
      esac
    fi
  fi
  return 1
}

# Base URL of a local provider's server; empty when the configuration does not tell.
local_base_url() { # provider
  local mf url=""
  mf="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/models.json"
  if [ -f "$mf" ]; then url=$(jq -r --arg p "$1" '.providers[$p].baseUrl // empty' "$mf" 2>/dev/null); fi
  if [ -z "$url" ] && [ "$1" = llama.cpp ]; then url="${LLAMA_BASE_URL:-}"; fi
  printf '%s\n' "$url"
}

# rc 0 when the provider is local and nothing accepts a connection at its URL. Any HTTP answer
# (401 too) and a slow answer both mean the server is up. Unknown URL or no curl: assume up.
local_provider_down() { # provider
  local url out
  provider_is_local "$1" || return 1
  url=$(local_base_url "$1")
  case "$url" in http://*|https://*) ;; *) return 1 ;; esac
  command -v curl >/dev/null 2>&1 || return 1
  out=$(curl -s -o /dev/null --connect-timeout 1 --max-time 2 -w '%{time_connect}' "$url" 2>/dev/null) && return 1
  [ -z "$(printf '%s' "$out" | tr -d '0.,')" ]
}

# Prints ready, not_ready or invalid for a provider, as `pi auth check` reports it.
# Built-in providers configured only through environment variables (llama.cpp via
# LLAMA_BASE_URL, for example) have no entry `pi auth check` can find, yet Pi lists
# their models. A local provider needs no account credential, so a local provider whose
# only failure is provider_not_found counts as ready.
provider_auth_status() { # provider
  local p="$1" json st
  json=$(pi auth check --provider "$(policy_auth_provider "$p")" --json 2>/dev/null)
  st=$(printf '%s' "$json" | jq -r '.status // "invalid"' 2>/dev/null)
  [ -n "$st" ] || st=invalid
  if [ "$st" != ready ] && provider_is_local "$p" \
    && [ "$(printf '%s' "$json" | jq -r '.reason // ""' 2>/dev/null)" = provider_not_found ]; then
    st=ready
  fi
  printf '%s\n' "$st"
}

# ---------------------------------------------------------------- catalog

_catalog_tsv() {
  echo "${_CATALOG_TSV:-$STATE_DIR/catalog.tsv}"
}

_catalog_field() {
  local p="$1" m="$2" idx="$3"
  awk -F'\t' -v p="$p" -v m="$m" -v i="$idx" '
    ($1==p) && (m=="" || $2==m) { print $i; exit }
  ' "$(_catalog_tsv)" 2>/dev/null
}

_models_dev_ensure() {
  local md_json="$1"
  local url="${PI_PILOT_MODELS_DEV_URL:-https://models.dev/api.json}"
  if [ ! -f "$md_json" ] || [ "$(_file_age "$md_json")" -ge 604800 ]; then
    local tmp="${md_json}.tmp"
    if curl -fsS --max-time 20 "$url" -o "$tmp" >/dev/null 2>&1 && jq -e 'type=="object"' "$tmp" >/dev/null 2>&1; then
      mv "$tmp" "$md_json"
    else
      rm -f "$tmp"
    fi
  fi
}

_row_tier_free() {
  local p="$1" m="$2" cost_in="$3" cost_out="$4" local_flag="$5"
  local pm="$p/$m" base="" tier_out free_out line rule pat val

  if _policy_blocks "$pm"; then
    printf 'block\tno\n'
    return 0
  fi

  while read -r rule pat val; do
    [ "$rule" = tier ] || continue
    case "$pm" in $pat) base="$val"; break ;; esac
  done < <(_policy_rules)

  local is_free=no
  if [ "$local_flag" != "yes" ]; then
    if [ "$m" != "${m%-free}" ]; then
      is_free=yes
    elif [ "$cost_in" = "0" ] && [ "$cost_out" = "0" ] && ! _policy_has_budget "$p"; then
      is_free=yes
    fi
  fi

  if [ "$is_free" = yes ] && ! _policy_has_approve_free "$pm"; then
    printf 'free-unapproved\t%s\n' "$is_free"
    return 0
  fi

  tier_out=${base:-unrated}
  printf '%s\t%s\n' "$tier_out" "$is_free"
}

# Prints `tier <provider/model> <tier>` rules for the tiers where the policy rates no model of a
# connected provider, so pi-pilot works with whatever accounts Pi has. One model per provider
# and tier. Reads a catalog built from the policy file alone.
#  - A model the shipped policy rates keeps that tier on any provider.
#  - Otherwise the output price (USD per 1M tokens) sets it: <=2.5 mechanical, <=10 normal,
#    above that complex; the newest model wins.
#  - Subscriptions come before API keys, then the cheaper model.
#  - Local models and models without a known price are used only when nothing else fits.
# Blocked models, unapproved free models and models rated by the user never appear here.
_auto_tier_rules() { # catalog md_json
  local catalog="$1" md_json="$2" t up served missing="" rows shipped oauth auth_file md_arg rule pat val p m skip
  for t in mechanical normal complex; do
    served=no; up="$t"
    awk -F'\t' -v t="$t" '$3=="ready" && $5==t {f=1} END {exit !f}' "$catalog" && served=yes
    if [ "$served" = no ] && [ "$(policy_prefer_local "$t")" != off ]; then
      while up=$(tier_up "$up"); do
        awk -F'\t' -v t="$up" '$3=="ready" && $4=="yes" && $5==t {f=1} END {exit !f}' "$catalog" && served=yes
      done
    fi
    [ "$served" = yes ] || missing="$missing $t"
  done
  [ -n "$missing" ] || return 0

  rows=$(mktemp "${STATE_DIR}/catalog.auto.XXXXXX")
  while IFS=$'\t' read -r p m val; do
    skip=no
    while read -r rule pat t; do
      [ "$rule" = tier ] || continue
      case "$p/$m" in $pat) skip=yes; break ;; esac
    done < <(_policy_rules)
    [ "$skip" = yes ] || printf '%s\t%s\t%s\n' "$p" "$m" "$val"
  done < <(awk -F'\t' -v OFS='\t' '$3=="ready" && $5=="unrated" {print $1, $2, $4}' "$catalog") > "$rows"

  shipped=$(awk '$1=="tier" {n=split($2,a,"/"); print a[n] "\t" $3}' "$(pw_repo_dir)/models.default.conf" 2>/dev/null)
  auth_file="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/auth.json"
  # Names only: credentials never leave the file.
  oauth=$(jq -r 'to_entries[] | select((.value | type) == "object" and .value.type == "oauth") | .key' "$auth_file" 2>/dev/null)
  if [ -f "$md_json" ]; then md_arg="$md_json"; else md_arg=/dev/null; fi
  jq -n -r --slurpfile md "$md_arg" --rawfile rows "$rows" --arg shipped "$shipped" --arg oauth "$oauth" --arg missing "$missing" '
    ($md[0] // {}) as $md
    | ($missing | split(" ") | map(select(. != ""))) as $missing
    | ($oauth | split("\n")) as $oauth
    | ($shipped | split("\n") | map(select(. != "") | split("\t")) | to_entries
        | map({key: .value[0], value: {tier: .value[1], ord: .key}}) | from_entries) as $shipped
    # Providers models.dev does not know (subscription logins, mostly) sell models of these labs.
    | ["anthropic", "openai", "google", "xai", "moonshotai", "zai", "deepseek", "alibaba", "minimax", "mistral"] as $labs
    | def info($p; $m; $base):
        $md[$p].models[$m] // first($labs[] as $l | $md[$l].models[$base] // empty) // {};
      [ $rows | split("\n")[] | select(. != "") | split("\t") as [$p, $m, $local]
        | ($m | split("/") | last) as $base
        | info($p; $m; $base) as $i
        | select(($i.status // "") != "deprecated" and $i.tool_call != false
            and (($i.modalities.output // ["text"]) == ["text"]))
        | { p: $p, m: $m, local: ($local == "yes"), sub: ($p | IN($oauth[])),
            price: $i.cost.output, date: ($i.release_date // ""), ship: $shipped[$base] }
        | .tier = (if .local then null elif .ship then .ship.tier elif .price == null then null
                   elif .price <= 2.5 then "mechanical" elif .price <= 10 then "normal" else "complex" end) ] as $all
    # Variants such as gpt-6-sol-healthcare give way to the plain model.
    | [ $all[] as $x
        | select($x.ship != null
            or ([ $all[] | select(.p == $x.p) | .m as $o | select($x.m | startswith($o + "-"))
                  | $x.m[($o | length) + 1:] | select(test("^[a-z]")) ] | length) == 0)
        | $x ] as $all
    | def pick:
        (map(select(.ship)) | sort_by(.ship.ord) | first)
        // ((map(.date) | max) as $newest | map(select(.date == $newest)) | sort_by(.m | length) | first);
      [ $missing[] as $t
        | [ $all[] | select(.tier == $t) ] | group_by(.p) | map(pick)
        | sort_by([(.sub | not), (.price // 0)])[]
        | "tier\t\(.p)/\(.m)\t\($t)" ] as $rules
    | if ($rules | length) > 0 then $rules[]
      elif ($missing | length) == 3 then
        ([ $all[] | select(.tier == null) ] | group_by(.p) | map(first)
          | sort_by([.local, (.sub | not)])[] | "tier\t\(.p)/\(.m)\tnormal")
      else empty end' 2>/dev/null
  rm -f "$rows"
}

_catalog_build() {
  local catalog="$1" md_json="$2"
  local _POLICY_FILE_ONLY=1
  local raw raw_with_auth tmp
  raw=$(mktemp "${STATE_DIR}/catalog.raw.XXXXXX")
  raw_with_auth=$(mktemp "${STATE_DIR}/catalog.auth.XXXXXX")
  tmp=$(mktemp "${STATE_DIR}/catalog.tmp.XXXXXX")

  # 1. list models from pi
  pi --list-models > "$raw"
  awk 'NR>1 && NF>=2 { print $1 "\t" $2 }' "$raw" > "$raw_with_auth"

  # 2. auth status per provider
  local providers p st
  providers=$(cut -f1 "$raw_with_auth" | sort -u)
  for p in $providers; do
    st=$(provider_auth_status "$p")
    awk -F'\t' -v OFS='\t' -v p="$p" -v s="$st" '$1==p { $3=s } { print }' "$raw_with_auth" > "$tmp"
    mv "$tmp" "$raw_with_auth"
  done

  # 3. models.dev enrichment
  _models_dev_ensure "$md_json"
  local md_arg
  if [ -f "$md_json" ]; then md_arg="$md_json"; else md_arg=<(echo '{}'); fi

  # 4. join
  jq -r -R --slurpfile md "$md_arg" '
    split("\t") as $r
    | ($md[0][$r[0]].models[$r[1]] // {}) as $m
    | [$r[0], $r[1], $r[2],
       ($m.cost.input // "" | tostring), ($m.cost.output // "" | tostring), ($m.cost.cache_read // "" | tostring),
       ($m.limit.context // "" | tostring), ($m.limit.output // "" | tostring),
       ($m.family // ""), ($m.canonical_model_id // ""), ($m.status // "")] | @tsv' "$raw_with_auth" > "$raw"
  tr '\t' '\037' < "$raw" > "${raw}.us"

  # 5. add local, tier, free columns
  local p m auth cost_in cost_out cost_cache ctx max_out family canonical status local_flag tf tier free
  while IFS=$'\037' read -r p m auth cost_in cost_out cost_cache ctx max_out family canonical status; do
    if provider_is_local "$p"; then local_flag=yes; else local_flag=no; fi
    tf=$(_row_tier_free "$p" "$m" "$cost_in" "$cost_out" "$local_flag")
    tier=${tf%%$'\t'*}
    free=${tf#*$'\t'}
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$p" "$m" "$auth" "$local_flag" "$tier" "$cost_in" "$cost_out" "$cost_cache" \
      "$ctx" "$max_out" "$family" "$canonical" "$free" "$status" >> "$tmp"
  done < "${raw}.us"

  # 6. tiers from the connected providers where the policy has none
  : > "$raw"
  if auto_tiers_enabled; then _auto_tier_rules "$tmp" "$md_json" > "$raw"; fi
  awk -F'\t' -v OFS='\t' -v f="$raw" '
    BEGIN { while ((getline line < f) > 0) { split(line, a, "\t"); tier[a[2]] = a[3] } }
    ($1 "/" $2) in tier { $5 = tier[$1 "/" $2] }
    { print }' "$tmp" > "$raw_with_auth"
  mv "$raw" "$STATE_DIR/auto-tiers"
  _auth_providers > "$STATE_DIR/auth-providers"
  mv "$raw_with_auth" "$catalog"
  rm -f "$tmp" "${raw}.us"
}

_auth_providers() { # names only, never credentials
  jq -r 'to_entries[] | "\(.key) \(.value.type? // "")"' "${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/auth.json" 2>/dev/null | sort
}

# rc 0 when a provider was added to or removed from Pi since the last build. Pi also rewrites
# auth.json to refresh tokens, so a newer file alone is not a change.
_auth_providers_changed() {
  local auth="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/auth.json" seen="$STATE_DIR/auth-providers"
  [ -f "$auth" ] || [ -s "$seen" ] || return 1
  [ ! -f "$auth" ] || ! [ "$seen" -nt "$auth" ] || return 1
  [ "$(_auth_providers)" = "$(cat "$seen" 2>/dev/null)" ] || return 0
  touch "$seen"
  return 1
}

catalog_ensure() {
  local refresh=0
  [ "${1:-}" = --refresh ] && refresh=1
  local catalog="$STATE_DIR/catalog.tsv" md_json="$STATE_DIR/models.dev.json"
  mkdir -p "$STATE_DIR"
  if [ "${PI_PILOT_CATALOG_NO_REBUILD:-0}" = 1 ]; then
    [ -f "$catalog" ] || return 0
    return 0
  fi
  local rebuild=0
  if [ ! -f "$catalog" ]; then
    rebuild=1
  elif [ "$(_file_age "$catalog")" -ge 86400 ]; then
    rebuild=1
  elif [ "$refresh" -eq 1 ]; then
    rebuild=1
  # Not "policy -nt catalog": bash 3.2 compares whole seconds, so an equal date can hide a change.
  elif ! [ "$catalog" -nt "$(policy_file)" ]; then
    rebuild=1
  elif _auth_providers_changed; then
    rebuild=1
  fi
  [ "$rebuild" -eq 0 ] || _catalog_build "$catalog" "$md_json"
}

catalog_rows() {
  catalog_ensure
  [ -f "$STATE_DIR/catalog.tsv" ] && cat "$STATE_DIR/catalog.tsv"
}

# ---------------------------------------------------------------- tiers

model_tier() {
  local pm="$1"
  local p="${pm%%/*}" m="${pm#*/}"
  catalog_ensure

  if _policy_blocks "$pm"; then
    echo block
    return 0
  fi

  local base="" rule pat val
  while read -r rule pat val; do
    [ "$rule" = tier ] || continue
    case "$pm" in $pat) base="$val"; break ;; esac
  done < <(_policy_rules)

  local cost_in cost_out local_flag
  cost_in=$(_catalog_field "$p" "$m" 6)
  cost_out=$(_catalog_field "$p" "$m" 7)
  local_flag=$(_catalog_field "$p" "$m" 4)

  local is_free=no
  if [ "$local_flag" != "yes" ]; then
    if [ "$m" != "${m%-free}" ]; then
      is_free=yes
    elif [ "$cost_in" = "0" ] && [ "$cost_out" = "0" ] && ! _policy_has_budget "$p"; then
      is_free=yes
    fi
  fi

  if [ "$is_free" = yes ] && ! _policy_has_approve_free "$pm"; then
    echo free-unapproved
    return 0
  fi

  echo "${base:-unrated}"
}

# ---------------------------------------------------------------- provider state and budgets

provider_mark_quota() {
  local p="$1" text="$2" pf="$STATE_DIR/providers.json" now reason until short
  mkdir -p "$STATE_DIR"
  now=$(date +%s)
  reason=$(printf '%s' "$text" | cut -c1-120)
  until=""

  local bs reset
  bs=$(budget_status "$p")
  if [ "$bs" != none ]; then
    reset=$(printf '%s' "$bs" | awk '{print $4}')
    until=$(_date_to_epoch "$reset")
  fi
  [ -z "$until" ] && until=$((now + 86400))
  short=$((now + 3600))

  [ -f "$pf" ] || echo '{}' > "$pf"
  local tmp
  tmp=$(mktemp)
  jq --arg p "$p" --argjson now "$now" --arg reason "$reason" \
     --argjson until "$until" --argjson short "$short" '
    .[$p] //= {exhausted_until: 0, reason: "", quota_errors: []}
    | .[$p].quota_errors += [$now]
    | .[$p].quota_errors = [.[$p].quota_errors[] | select(. > $now - 86400)]
    | .[$p].reason = $reason
    | .[$p].exhausted_until = (if (.[$p].quota_errors | length) >= 3 then $until else $short end)
  ' "$pf" > "$tmp" && mv "$tmp" "$pf"
}

provider_exhausted() {
  local p="$1" auth until reason now bs pct
  catalog_ensure

  # Set by cmd_spawn for local servers that did not answer.
  case " ${LOCAL_DOWN:-} " in *" $p "*) echo "local server does not respond"; return 0 ;; esac

  auth=$(_catalog_field "$p" "" 3)
  if [ -z "$auth" ]; then
    echo "not in catalog"
    return 0
  fi
  if [ "$auth" != ready ]; then
    echo "auth $auth"
    return 0
  fi

  bs=$(budget_status "$p" 2>/dev/null)
  if [ "$bs" != none ]; then
    pct=$(printf '%s' "$bs" | awk '{print $3}')
    if [ "${pct:-0}" -ge 100 ]; then
      echo "budget ${pct}%"
      return 0
    fi
  fi

  local pf="$STATE_DIR/providers.json"
  if [ -f "$pf" ]; then
    now=$(date +%s)
    until=$(jq -r --arg p "$p" '.[$p].exhausted_until // 0' "$pf" 2>/dev/null)
    reason=$(jq -r --arg p "$p" '.[$p].reason // ""' "$pf" 2>/dev/null)
    if [ "${until:-0}" -gt "$now" ] 2>/dev/null; then
      echo "$reason"
      return 0
    fi
  fi
  return 1
}

period_bounds() {
  perl -MPOSIX -e '
    my ($spec, $today) = @ARGV; my ($y,$m,$d) = split /-/, $today;
    my $t = POSIX::mktime(0,0,12,$d,$m-1,$y-1900);
    my ($per, $reset) = $spec =~ m{/(month|week|day)(?:@(\w+))?$} or exit 2;
    my $fmt = sub { POSIX::strftime("%Y-%m-%d", localtime($_[0])) };
    if ($per eq "day") { print $fmt->($t), " ", $fmt->($t + 86400), "\n"; exit 0 }
    if ($per eq "week") {
      my %w = (sun=>0,mon=>1,tue=>2,wed=>3,thu=>4,fri=>5,sat=>6); my $r = defined $reset ? $w{lc $reset} : 1;
      exit 2 unless defined $r; my $wd = (localtime($t))[6]; my $back = ($wd - $r) % 7;
      my $s = $t - $back * 86400; print $fmt->($s), " ", $fmt->($s + 7 * 86400), "\n"; exit 0 }
    my $r = defined $reset ? $reset : 1; exit 2 unless $r =~ /^\d+$/ && $r >= 1 && $r <= 28;
    my ($sy, $sm) = ($y, $m); if ($d < $r) { $sm--; if ($sm < 1) { $sm = 12; $sy-- } }
    my ($ny, $nm) = ($sy, $sm + 1); if ($nm > 12) { $nm = 1; $ny++ }
    printf "%04d-%02d-%02d %04d-%02d-%02d\n", $sy, $sm, $r, $ny, $nm, $r;
  ' "$1" "${PI_PILOT_TODAY:-$(date +%Y-%m-%d)}"
}

provider_spend() {
  local p="$1" since="$2" cost_in cost_out local_flag
  catalog_ensure
  cost_in=$(_catalog_field "$p" "" 6)
  cost_out=$(_catalog_field "$p" "" 7)
  if provider_is_local "$p"; then local_flag=1; else local_flag=0; fi

  local since_norm
  since_norm=$(printf '%s' "$since" | tr -d '-')

  local total=0 est=0 f date model cost tin tout line
  for f in "$PI_PILOT_HOME"/logs/*/*-*.summary.md; do
    [ -f "$f" ] || continue
    date=$(basename "$f" | sed -n 's/.*-\([0-9]\{8\}\)-.*/\1/p')
    [ -n "$date" ] && [ "$date" -ge "$since_norm" ] || continue
    model=""; cost=""; tin=""; tout=""
    while IFS= read -r line; do
      case "$line" in
        "- Model: "*)
          model=${line#"- Model: "}
          model=$(printf '%s' "$model" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
          ;;
        "- Cost (USD): "*)
          cost=${line#"- Cost (USD): "}
          cost=$(printf '%s' "$cost" | tr -d '[:space:]')
          ;;
        "- Tokens: in "*", out "*)
          tin=${line#"- Tokens: in "}; tin=${tin%%, out *}
          tout=${line##*, out }; tout=${tout%%[^0-9]*}
          ;;
      esac
    done < "$f"
    case "$model" in
      "$p"/*)
        if awk -v c="$cost" 'BEGIN { exit (c+0 == 0) ? 0 : 1 }' && [ "$local_flag" -eq 0 ] && { [ -n "$cost_in" ] || [ -n "$cost_out" ]; }; then
          local add
          add=$(awk -v tin="${tin:-0}" -v tout="${tout:-0}" -v ci="${cost_in:-0}" -v co="${cost_out:-0}" 'BEGIN { printf "%.8f", (tin*ci + tout*co)/1e6 }')
          total=$(awk -v a="$total" -v b="$add" 'BEGIN { printf "%.8f", a+b }')
          est=$((est + 1))
        else
          total=$(awk -v a="$total" -v b="$cost" 'BEGIN { printf "%.8f", a+b }')
        fi
        ;;
    esac
  done
  printf '%s %s\n' "$(awk -v t="$total" 'BEGIN { printf "%.4f", t }')" "$est"
}

# OpenCode Go plan usage from the official endpoint (5-hour, weekly, and monthly windows, each
# with a percentage of the plan allowance). The API key comes from `pi auth print-api-key`, lives
# only in a local variable, and reaches curl on stdin (`-K -`): never argv, logs, or files. The
# response (no secrets) is cached for PI_PILOT_GO_USAGE_MAX_AGE seconds (default 300). With
# PI_PILOT_CATALOG_NO_REBUILD=1 (the SessionStart hook) only the cache is read: no network.
go_usage_fetch() {
  local cache="$STATE_DIR/go-usage.json" max="${PI_PILOT_GO_USAGE_MAX_AGE:-300}" url tmp key rc
  url="${PI_PILOT_GO_USAGE_URL:-https://opencode.ai/inference/go/v1/usage}"
  if [ -f "$cache" ] && { [ "${PI_PILOT_CATALOG_NO_REBUILD:-0}" = 1 ] || [ "$(_file_age "$cache")" -lt "$max" ]; }; then
    cat "$cache"; return 0
  fi
  [ "${PI_PILOT_CATALOG_NO_REBUILD:-0}" = 1 ] && return 1
  mkdir -p "$STATE_DIR" 2>/dev/null || return 1
  tmp=$(mktemp "$STATE_DIR/.go-usage.XXXXXX") || return 1
  case "$url" in
    file://*)
      curl -fsS --max-time 8 "$url" -o "$tmp" 2>/dev/null; rc=$? ;;
    *)
      key=$(pi auth print-api-key --provider opencode-go 2>/dev/null) || key=""
      if [ -z "$key" ]; then rm -f "$tmp"; [ -f "$cache" ] && { cat "$cache"; return 0; }; return 1; fi
      key=$(printf '%s' "$key" | sed 's/[\\"]/\\&/g')
      printf 'header = "Authorization: Bearer %s"\n' "$key" | curl -fsS --max-time 8 -K - "$url" -o "$tmp" 2>/dev/null
      rc=$?; key="" ;;
  esac
  if [ "$rc" -eq 0 ] && jq -e '.usage.monthly.percent | numbers' "$tmp" >/dev/null 2>&1; then
    mv "$tmp" "$cache"; cat "$cache"; return 0
  fi
  rm -f "$tmp"
  [ -f "$cache" ] && { cat "$cache"; return 0; }
  return 1
}

go_usage_status() { # prints "<pct> <reset YYYY-MM-DD> <window>" for the most-used window (rate-limited counts as 100)
  local j
  j=$(go_usage_fetch) || return 1
  printf '%s' "$j" | jq -r '
    [.usage | to_entries[]
      | {w: ({rolling: "5h", weekly: "week", monthly: "month"}[.key] // .key),
         p: (if .value.status == "rate-limited" then 100 else (.value.percent // 0 | floor) end),
         r: ((.value.resetsAt // "") | .[0:10])}]
    | max_by(.p) | "\(.p) \(.r) \(.w)"' 2>/dev/null
}

go_usage_windows() { # prints "<window> <pct> <resetsAt>" for 5h, week, month (rate-limited counts as 100)
  local j out
  j=$(go_usage_fetch) || return 1
  [ -n "$j" ] || return 1
  out=$(printf '%s' "$j" | jq -r '
    .usage as $u
    | ["rolling", "weekly", "monthly"]
    | .[] as $k
    | {w: ({rolling: "5h", weekly: "week", monthly: "month"}[$k] // $k),
       p: (if ($u[$k].status // "") == "rate-limited" then 100 else ($u[$k].percent // 0 | floor) end),
       r: ($u[$k].resetsAt // "")}
    | select(.r != "")
    | "\(.w) \(.p) \(.r)"' 2>/dev/null)
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}

go_usage_line() { # prints "5h N%, week N%, month N%" from the cache or a refresh
  local j
  j=$(go_usage_fetch) || return 1
  printf '%s' "$j" | jq -r '[.usage.rolling.percent, .usage.weekly.percent, .usage.monthly.percent]
    | "5h \(.[0] // "?")%, week \(.[1] // "?")%, month \(.[2] // "?")%"' 2>/dev/null
}

budget_status() {
  local p="$1" spec bounds start reset spent est amount pct
  spec=$(_policy_budget_spec "$p")
  if [ -z "$spec" ] || [ "$spec" = none ]; then
    echo none
    return 0
  fi
  if [ "$spec" = go-usage ]; then
    local gs
    gs=$(go_usage_status) || { echo none; return 0; }
    [ -n "$gs" ] || { echo none; return 0; }
    set -- $gs
    printf -- '- go %s %s %s\n' "$1" "$2" "$3"
    return 0
  fi
  bounds=$(period_bounds "$spec")
  if [ $? -ne 0 ]; then
    echo none
    return 0
  fi
  start=$(printf '%s' "$bounds" | awk '{print $1}')
  reset=$(printf '%s' "$bounds" | awk '{print $2}')
  read -r spent est < <(provider_spend "$p" "$start")
  amount=$(printf '%s' "$spec" | sed 's|/.*||')
  pct=$(awk -v s="$spent" -v a="$amount" 'BEGIN { if (a+0 == 0) print 0; else printf "%d", s*100/a }')
  printf '%s %s %s %s %s\n' "$spent" "$amount" "$pct" "$reset" "$start"
}

# ---------------------------------------------------------------- failover

_is_zdr_allowed() {
  local pm="$1"
  local p="${pm%%/*}"
  local m="${pm#*/}"
  local entry base
  for entry in $(zdr_models); do
    base="${entry%%@*}"
    case "$base" in
      */*)
        [ "$base" = "$pm" ] && return 0
        ;;
      *)
        [ "$p" = "opencode-go" ] && [ "$base" = "$m" ] && return 0
        ;;
    esac
  done
  return 1
}

_failover_primary() {
  local tier="$1" zdr="$2" tmp rule pat val
  tmp=$(mktemp)
  _policy_tier_rules_ordered | while read -r rule pat val; do
    [ "$val" = "$tier" ] || continue
    [ -s "$tmp" ] && break
    local p m auth local_flag mtier cost_in cost_out cost_cache ctx max_out family canonical free status
    while IFS=$'\037' read -r p m auth local_flag mtier cost_in cost_out cost_cache ctx max_out family canonical free status; do
      [ "$mtier" = "$tier" ] || continue
      case "$p/$m" in $pat) ;; *) continue ;; esac
      [ "$auth" = ready ] || continue
      if [ "$zdr" = zdr ] && ! provider_is_local "$p" && ! _is_zdr_allowed "$p/$m"; then continue; fi
      printf '%s\t%s\t%s\t%s\n' "$p" "$m" "$family" "$canonical" > "$tmp"
      break
    done < <(catalog_rows | tr '\t' '\037')
  done
  cat "$tmp" 2>/dev/null
  rm -f "$tmp"
}

_failover_candidate() {
  local p="$1" tier="$2" primary_p="$3" primary_m="$4" primary_can="$5" primary_fam="$6" zdr="$7"
  local p0 m auth local_flag mtier cost_in cost_out cost_cache ctx max_out family canonical free status
  # rated model: choose the matching row with the lowest policy rule order;
  # preserve catalog order on ties.
  local best_model="" best_order=""
  while IFS=$'\037' read -r p0 m auth local_flag mtier cost_in cost_out cost_cache ctx max_out family canonical free status; do
    [ "$p0" = "$p" ] || continue
    [ "$mtier" = "$tier" ] || continue
    if [ "$zdr" = zdr ] && ! provider_is_local "$p" && ! _is_zdr_allowed "$p/$m"; then continue; fi
    local rule_order
    rule_order=$(_tier_rule_order "$p/$m" "$tier")
    [ -z "$rule_order" ] && rule_order=9999
    if [ -z "$best_model" ] || [ "$rule_order" -lt "$best_order" ]; then
      best_model=$m
      best_order=$rule_order
    fi
  done < <(catalog_rows | tr '\t' '\037')
  if [ -n "$best_model" ]; then
    local how=rated
    ! _is_auto_tier "$p/$best_model" || how=auto-rated
    printf '%s\t%s %s' "$best_model" "$how" "$tier"
    return 0
  fi
  # A preferred local model rated in a higher tier also serves this one.
  if provider_is_local "$p" && [ "$(policy_prefer_local "$tier")" != off ]; then
    local up="$tier" up_order
    while up=$(tier_up "$up"); do
      best_model=""; best_order=""
      while IFS=$'\037' read -r p0 m auth local_flag mtier cost_in cost_out cost_cache ctx max_out family canonical free status; do
        [ "$p0" = "$p" ] || continue
        [ "$mtier" = "$up" ] || continue
        up_order=$(_tier_rule_order "$p/$m" "$up")
        [ -z "$up_order" ] && up_order=9999
        if [ -z "$best_model" ] || [ "$up_order" -lt "$best_order" ]; then
          best_model=$m
          best_order=$up_order
        fi
      done < <(catalog_rows | tr '\t' '\037')
      if [ -n "$best_model" ]; then
        printf '%s\trated %s, serves %s' "$best_model" "$up" "$tier"
        return 0
      fi
    done
  fi
  # canonical match
  if [ -n "$primary_can" ]; then
    while IFS=$'\037' read -r p0 m auth local_flag mtier cost_in cost_out cost_cache ctx max_out family canonical free status; do
      [ "$p0" = "$p" ] || continue
      [ "$canonical" = "$primary_can" ] || continue
      [ "$mtier" != block ] || continue
      if [ "$zdr" = zdr ] && ! provider_is_local "$p" && ! _is_zdr_allowed "$p/$m"; then continue; fi
      printf '%s\tcanonical %s' "$m" "$primary_can"
      return 0
    done < <(catalog_rows | tr '\t' '\037')
  fi
  # family match
  if [ -n "$primary_fam" ]; then
    while IFS=$'\037' read -r p0 m auth local_flag mtier cost_in cost_out cost_cache ctx max_out family canonical free status; do
      [ "$p0" = "$p" ] || continue
      [ "$family" = "$primary_fam" ] || continue
      [ "$mtier" != block ] || continue
      if [ "$zdr" = zdr ] && ! provider_is_local "$p" && ! _is_zdr_allowed "$p/$m"; then continue; fi
      printf '%s\tfamily %s' "$m" "$primary_fam"
      return 0
    done < <(catalog_rows | tr '\t' '\037')
  fi
}

_tier_rule_order() {
  local pm="$1" tier="$2" n=0 rule pat val
  _policy_tier_rules_ordered | while read -r rule pat val; do
    n=$((n + 1))
    [ "$val" = "$tier" ] || continue
    case "$pm" in $pat) echo "$n"; return 0 ;; esac
  done
}

failover_order() {
  local tier="$1" zdr="${2:-}"
  catalog_ensure
  local primary primary_p primary_m primary_fam primary_can candidates
  primary=$(_failover_primary "$tier" "$zdr")
  primary_p=""; primary_m=""; primary_fam=""; primary_can=""
  if [ -n "$primary" ]; then
    primary_p=${primary%%$'\t'*}; local r1=${primary#*$'\t'}
    primary_m=${r1%%$'\t'*}; local r2=${r1#*$'\t'}
    primary_fam=${r2%%$'\t'*}; primary_can=${r2#*$'\t'}
  fi

  local mode
  mode=$(_policy_failover_mode "$tier")

  candidates=$(mktemp)
  local providers p auth cand m reason cost_in cost_out local_flag mtier rated rule_order
  providers=$(catalog_rows | cut -f1 | sort -u)
  for p in $providers; do
    auth=$(_catalog_field "$p" "" 3)
    [ "$auth" = ready ] || continue
    provider_exhausted "$p" >/dev/null 2>&1 && continue
    cand=$(_failover_candidate "$p" "$tier" "$primary_p" "$primary_m" "$primary_can" "$primary_fam" "$zdr")
    [ -n "$cand" ] || continue
    if [ "$mode" = auto ]; then
      [ "$p" = "$primary_p" ] || _policy_has_budget "$p" || provider_is_local "$p" || continue
    fi
    m=${cand%%$'\t'*}
    reason=${cand#*$'\t'}
    cost_in=$(_catalog_field "$p" "$m" 6)
    cost_out=$(_catalog_field "$p" "$m" 7)
    local_flag=$(_catalog_field "$p" "$m" 4)
    mtier=$(_catalog_field "$p" "$m" 5)
    if [ "$mtier" = "$tier" ]; then
      rated=yes
      rule_order=$(_tier_rule_order "$p/$m" "$tier")
      [ -z "$rule_order" ] && rule_order=9999
    else
      rated=no
      rule_order=9999
    fi
    local cost_sum
    if [ -n "$cost_in" ] && [ -n "$cost_out" ]; then
      cost_sum=$(awk -v a="$cost_in" -v b="$cost_out" 'BEGIN { printf "%.6f", a+b }')
    else
      cost_sum=""
    fi
    # append price to reason if priced
    if [ -n "$cost_in" ] && [ -n "$cost_out" ]; then
      reason="${reason}; price ${cost_in}+${cost_out}"
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$p" "$m" "$reason" "$cost_sum" "$local_flag" "$rated" "$rule_order" >> "$candidates"
  done

  if [ "$mode" = auto ]; then
    # Preferred local entries first, then the rest. In each group: rated by rule order,
    # then non-rated by cost (empty last).
    local group groups=any
    [ "$(policy_prefer_local "$tier")" = off ] || groups="yes no"
    for group in $groups; do
      awk -F'\t' -v OFS='\t' -v g="$group" '$6=="yes" && (g=="any" || g==$5 || (g=="no" && $5!="yes"))' "$candidates" | \
        sort -t$'\t' -k7,7n | cut -f1-3
      awk -F'\t' -v OFS='\t' -v g="$group" '$6=="no" && (g=="any" || g==$5 || (g=="no" && $5!="yes")) { if ($4=="") $4="999999999"; print }' "$candidates" | \
        sort -t$'\t' -k4,4n -k5,5 | cut -f1-3
    done
  else
    local token prov
    for token in $mode; do
      if [ "$token" = local ]; then
        for prov in $(awk -F'\t' '$5=="yes" {print $1}' "$candidates" | sort -u); do
          awk -F'\t' -v p="$prov" '$1==p {print $1 "\t" $2 "\t" $3}' "$candidates"
        done
      else
        prov="$token"
        awk -F'\t' -v p="$prov" '$1==p {print $1 "\t" $2 "\t" $3}' "$candidates"
      fi
    done
  fi
  rm -f "$candidates"
}

# In auto failover mode, list ready providers that have an equivalent model but are excluded
# because they are neither the primary provider, budget-configured, nor local.
_failover_excluded() {
  local tier="$1" zdr="${2:-}"
  catalog_ensure
  local primary primary_p primary_m primary_fam primary_can
  primary=$(_failover_primary "$tier" "$zdr")
  primary_p=""; primary_m=""; primary_fam=""; primary_can=""
  if [ -n "$primary" ]; then
    primary_p=${primary%%$'\t'*}; local r1=${primary#*$'\t'}
    primary_m=${r1%%$'\t'*}; local r2=${r1#*$'\t'}
    primary_fam=${r2%%$'\t'*}; primary_can=${r2#*$'\t'}
  fi

  local mode
  mode=$(_policy_failover_mode "$tier")
  [ "$mode" = auto ] || return 0

  local providers p auth cand m
  providers=$(catalog_rows | cut -f1 | sort -u)
  for p in $providers; do
    auth=$(_catalog_field "$p" "" 3)
    [ "$auth" = ready ] || continue
    provider_exhausted "$p" >/dev/null 2>&1 && continue
    [ "$p" = "$primary_p" ] && continue
    _policy_has_budget "$p" && continue
    provider_is_local "$p" && continue
    cand=$(_failover_candidate "$p" "$tier" "$primary_p" "$primary_m" "$primary_can" "$primary_fam" "$zdr")
    [ -n "$cand" ] || continue
    m=${cand%%$'\t'*}
    printf '  (not configured) %s/%s  — enable with: pi-pilot models set budget %s <amount>/<period>[@reset] | none\n' "$p" "$m" "$p"
  done
}

default_model() {
  local tier="$1" zdr="${2:-}" first primary primary_p reason
  first=$(failover_order "$tier" ${zdr:+"$zdr"} | head -n 1)
  [ -n "$first" ] || { _auto_neighbour "$tier" "$zdr"; return; }
  primary=$(_failover_primary "$tier" "$zdr")
  primary_p=${primary%%$'\t'*}
  local fp
  fp=${first%%$'\t'*}
  local p m r
  p=${first%%$'\t'*}; local rr=${first#*$'\t'}
  m=${rr%%$'\t'*}; r=${rr#*$'\t'}
  if [ -n "$primary_p" ] && [ "$fp" != "$primary_p" ]; then
    if provider_is_local "$fp" && [ "$(policy_prefer_local "$tier")" != off ] && ! provider_exhausted "$primary_p" >/dev/null 2>&1; then
      printf '%s/%s\tlocal preferred — %s\n' "$p" "$m" "$r"
    else
      reason=$(provider_exhausted "$primary_p" 2>/dev/null || echo "unavailable")
      printf '%s/%s\tfailover: %s %s — %s\n' "$p" "$m" "$primary_p" "$reason" "$r"
    fi
  else
    printf '%s/%s\t%s\n' "$p" "$m" "$r"
  fi
}

# A connected provider may have no model in <tier>. Then an auto-rated model of the next tier
# serves it. Never complex: those models cost too much to be picked without a decision.
_auto_neighbour() { # tier zdr
  local other first p m
  case "$1" in normal) other=mechanical ;; *) other=normal ;; esac
  auto_tiers_enabled || return 1
  first=$(failover_order "$other" ${2:+"$2"} | head -n 1)
  [ -n "$first" ] || return 1
  p=$(printf '%s' "$first" | cut -f1); m=$(printf '%s' "$first" | cut -f2)
  _is_auto_tier "$p/$m" || return 1
  printf '%s/%s\tauto-rated %s, serves %s\n' "$p" "$m" "$other" "$1"
}

# Next tier up (mechanical -> normal -> complex). rc 1 for complex or unknown tiers.
tier_up() {
  case "$1" in
    mechanical) echo normal ;;
    normal) echo complex ;;
    *) return 1 ;;
  esac
}

# Usable models for <tier>: the provider passes failover_order's filters and, with zdr, the
# model is local or ZDR-allowlisted. Unless prefer-local is off, local models come first and
# those rated in a higher tier are included. Then policy rule order, then price.
tier_candidates() {
  local tier="$1" zdr="${2:-}" providers p m mtier local_flag price rank ord pref up1="" up2=""
  catalog_ensure
  providers=$(failover_order "$tier" ${zdr:+$zdr} | cut -f1 | sort -u)
  [ -n "$providers" ] || return 0
  pref=$(policy_prefer_local "$tier")
  if [ "$pref" != off ]; then
    up1=$(tier_up "$tier") || up1=""
    if [ -n "$up1" ]; then up2=$(tier_up "$up1") || up2=""; fi
  fi
  catalog_rows | awk -F'\t' -v t="$tier" -v u1="$up1" -v u2="$up2" -v pref="$pref" '
    {
      rank = -1
      if ($5 == t) rank = (pref != "off" && $4 == "yes") ? 0 : 3
      else if ($4 == "yes" && u1 != "" && $5 == u1) rank = 1
      else if ($4 == "yes" && u2 != "" && $5 == u2) rank = 2
      if (rank >= 0) printf "%d\t%s\t%s\t%s\t%s\t%.6f\n", rank, $1, $2, $5, $4, ($6 == "" ? 0 : $6) + ($7 == "" ? 0 : $7)
    }' |
    while IFS=$'\t' read -r rank p m mtier local_flag price; do
      printf '%s\n' "$providers" | grep -qxF -- "$p" || continue
      if [ -n "$zdr" ] && [ "$local_flag" != yes ]; then _is_zdr_allowed "$p/$m" || continue; fi
      ord=$(_tier_rule_order "$p/$m" "$mtier"); [ -n "$ord" ] || ord=9999
      printf '%s\t%s\t%s\t%s/%s\n' "$rank" "$ord" "$price" "$p" "$m"
    done | sort -t "$(printf '\t')" -k1,1n -k2,2n -k3,3n | cut -f4
}

# ---------------------------------------------------------------- CLI

_models_usage() {
  cat <<EOF
Usage:
  $PROG models [list] [--tier <t>]
  $PROG models --providers [--refresh]
  $PROG models failover [<tier>]
  $PROG models set (tier|block|unblock|local|budget|failover|extension|worker-extension|zdr|zdr-repo) ...
  $PROG models set prefer-local [<tier>|all] always|margin <N>|off
  $PROG models set auto-tiers on|off
  $PROG models set elo (k-new|k|provisional-games|min-games|cost-margin) <N>
  $PROG models show
  $PROG models --role <role>
  $PROG models suggest <role> [--repo <name>]
  $PROG models approve <provider/model> [--accept-risks]
  $PROG models revoke <provider/model>
EOF
}

_ensure_user_policy() {
  [ -f "$PI_PILOT_HOME/models.conf" ] && return 0
  mkdir -p "$PI_PILOT_HOME"
  local repo
  repo=$(pw_repo_dir) || die "cannot locate the pi-pilot clone"
  cp "$repo/models.default.conf" "$PI_PILOT_HOME/models.conf"
}

_models_list() {
  local tier=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --tier) need_val "$@"; tier="$2"; shift 2 ;;
      -h|--help) _models_usage; return 0 ;;
      *) usage_die "unknown list option: $1" ;;
    esac
  done
  catalog_ensure
  local p m auth local_flag mtier cost_in cost_out cost_cache ctx max_out family canonical free status disp
  while IFS=$'\037' read -r p m auth local_flag mtier cost_in cost_out cost_cache ctx max_out family canonical free status; do
    [ "$mtier" = block ] && continue
    [ -n "$tier" ] && [ "$mtier" != "$tier" ] && continue
    case "$mtier" in free-unapproved) disp="free (needs approval)" ;; *) disp="$mtier" ;; esac
    printf '%s/%s\t%s\t%s\t%s/%s\t%s\n' "$p" "$m" "$disp" "$auth" "$cost_in" "$cost_out" "$ctx"
  done < <(catalog_rows | tr '\t' '\037')
}

_models_providers() {
  local refresh=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --refresh) refresh=1; shift ;;
      -h|--help) _models_usage; return 0 ;;
      *) usage_die "unknown providers option: $1" ;;
    esac
  done
  [ "$refresh" -eq 1 ] && catalog_ensure --refresh || catalog_ensure
  local p auth count local_flag bs spent amount pct reset reason
  for p in $(catalog_rows | cut -f1 | sort -u); do
    auth=$(_catalog_field "$p" "" 3)
    count=$(catalog_rows | awk -F'\t' -v p="$p" '$1==p {n++} END {print n+0}')
    local_flag=$(_catalog_field "$p" "" 4)
    printf '%s\t%s\t%d\t%s' "$p" "$auth" "$count" "$local_flag"
    bs=$(budget_status "$p")
    if [ "$bs" != none ]; then
      spent=$(printf '%s' "$bs" | awk '{print $1}')
      amount=$(printf '%s' "$bs" | awk '{print $2}')
      pct=$(printf '%s' "$bs" | awk '{print $3}')
      reset=$(printf '%s' "$bs" | awk '{print $4}')
      if [ "$amount" = go ]; then
        printf '\tbudget go-usage (%s; binding: %s %s%%, resets %s)' "$(go_usage_line)" "$(printf '%s' "$bs" | awk '{print $5}')" "$pct" "$reset"
      else
        printf '\tbudget %s/%s USD (%s%%, resets %s)' "$spent" "$amount" "$pct" "$reset"
      fi
    else
      printf '\tbudget none'
    fi
    if provider_exhausted "$p" >/dev/null 2>&1; then
      reason=$(provider_exhausted "$p" 2>/dev/null)
      printf '\tEXHAUSTED: %s' "$reason"
    fi
    if [ "$auth" != ready ]; then
      printf '\tfix: pi auth login %s' "$(policy_auth_provider "$p")"
    fi
    printf '\n'
  done
}

_models_failover() {
  local tier="${1:-}"
  if [ -z "$tier" ]; then
    for tier in mechanical normal complex; do
      printf '%s:\n' "$tier"
      failover_order "$tier" | while IFS=$'\t' read -r p m r; do printf '  %s/%s\t%s\n' "$p" "$m" "$r"; done
      _failover_excluded "$tier"
    done
  else
    printf '%s:\n' "$tier"
    failover_order "$tier" | while IFS=$'\t' read -r p m r; do printf '  %s/%s\t%s\n' "$p" "$m" "$r"; done
    _failover_excluded "$tier"
  fi
}

_set_tier() {
  [ $# -eq 2 ] || usage_die "models set tier <glob> <mechanical|normal|complex|unrated>"
  case "$2" in mechanical|normal|complex|unrated) ;; *) usage_die "models set tier: invalid tier '$2'" ;; esac
  _policy_remove tier "$1"
  printf 'tier\t%s\t%s\n' "$1" "$2" >> "$(policy_file)"
  echo "set: tier $1 $2"
}

_set_block() {
  [ $# -eq 1 ] || usage_die "models set block <glob>"
  _policy_remove block "$1"
  printf 'block\t%s\n' "$1" >> "$(policy_file)"
  echo "set: block $1"
}

_set_unblock() {
  [ $# -eq 1 ] || usage_die "models set unblock <glob>"
  case "$1" in */muse-spark-*) die "cannot unblock */muse-spark-*" ;; esac
  _policy_remove block "$1"
  echo "set: unblock $1"
}

_set_local() {
  [ $# -eq 2 ] || usage_die "models set local <provider> on|off"
  case "$2" in on|off) ;; *) usage_die "models set local: value must be on or off" ;; esac
  _policy_remove local "$1"
  printf 'local\t%s\t%s\n' "$1" "$2" >> "$(policy_file)"
  echo "set: local $1 $2"
}

_set_budget() {
  [ $# -eq 2 ] || usage_die "models set budget <provider> <amount>/<month|week|day>[@<reset>] | none | go-usage"
  local spec="$2"
  if [ "$spec" = go-usage ] && [ "$1" != opencode-go ]; then
    usage_die "models set budget: go-usage reads the OpenCode Go usage endpoint and applies only to opencode-go"
  fi
  if [ "$spec" != none ] && [ "$spec" != go-usage ]; then
    if ! printf '%s' "$spec" | grep -qE '^[0-9]+(\.[0-9]+)?/(month|week|day)(@[a-zA-Z0-9]+)?$'; then
      usage_die "models set budget: invalid syntax '$spec'"
    fi
    local per reset
    per=$(printf '%s' "$spec" | sed 's|.*/||; s|@.*||')
    reset=$(printf '%s' "$spec" | sed -n 's|.*@||p')
    if [ -n "$reset" ]; then
      case "$per" in
        month)
          if ! [ "$reset" -ge 1 ] 2>/dev/null || ! [ "$reset" -le 28 ] 2>/dev/null; then
            usage_die "models set budget: month reset must be 1-28"
          fi
          ;;
        week)
          case "$reset" in [Mm]on|[Tt]ue|[Ww]ed|[Tt]hu|[Ff]ri|[Ss]at|[Ss]un) ;; *) usage_die "models set budget: week reset must be mon-sun" ;; esac
          ;;
      esac
    fi
  fi
  _policy_remove budget "$1"
  printf 'budget\t%s\t%s\n' "$1" "$spec" >> "$(policy_file)"
  echo "set: budget $1 $spec"
}

_set_failover() {
  [ $# -ge 2 ] || usage_die "models set failover <tier> auto | <provider>..."
  local tier="$1"; shift
  case "$tier" in mechanical|normal|complex) ;; *) usage_die "models set failover: invalid tier '$tier'" ;; esac
  local val
  val=$(printf '%s' "$*")
  _policy_remove failover "$tier"
  printf 'failover\t%s\t%s\n' "$tier" "$val" >> "$(policy_file)"
  echo "set: failover $tier $val"
}

_set_prefer_local() { # [<tier>|all] always|off|margin <N>
  local scope=all val
  case "${1:-}" in all|mechanical|normal|complex) scope="$1"; shift ;; esac
  case "$#:${1:-}" in
    1:always|1:off) val="$1" ;;
    2:margin)
      printf '%s' "$2" | grep -qE '^[0-9]+$' || usage_die "models set prefer-local: margin must be a non-negative integer"
      val="margin $2" ;;
    *) usage_die "models set prefer-local [<tier>|all] always|margin <N>|off" ;;
  esac
  _policy_remove prefer-local "$scope"
  printf 'prefer-local\t%s\t%s\n' "$scope" "$val" >> "$(policy_file)"
  echo "set: prefer-local $scope $val"
}

_set_auto_tiers() {
  case "$#:${1:-}" in 1:on|1:off) ;; *) usage_die "models set auto-tiers on|off" ;; esac
  _policy_remove auto-tiers on; _policy_remove auto-tiers off
  [ "$1" = on ] || printf 'auto-tiers\toff\n' >> "$(policy_file)"
  echo "set: auto-tiers $1"
}

_set_elo() {
  [ $# -eq 2 ] || usage_die "models set elo <key> <N>"
  case "$1" in
    k-new|k|provisional-games|min-games|cost-margin) ;;
    *) usage_die "models set elo: unknown key '$1'" ;;
  esac
  if ! printf '%s' "$2" | grep -qE '^[0-9]+$'; then
    usage_die "models set elo: value must be a non-negative integer"
  fi
  _policy_remove elo "$1"
  printf 'elo\t%s\t%s\n' "$1" "$2" >> "$(policy_file)"
  echo "set: elo $1 $2"
}

_set_extension() {
  [ $# -ge 2 ] && [ $# -le 3 ] || usage_die "models set extension <provider> <source> [<auth-provider>] | <provider> none"
  local prov="$1" path="$2" auth="${3:-}"
  if [ "$path" = none ]; then
    [ -z "$auth" ] || usage_die "models set extension <provider> none takes no auth provider"
    _policy_remove extension "$prov"
    echo "set: extension $prov none"
    return 0
  fi
  extension_source_valid "$path"
  _policy_remove extension "$prov"
  if [ -n "$auth" ]; then
    printf 'extension\t%s\t%s\t%s\n' "$prov" "$path" "$auth" >> "$(policy_file)"
  else
    printf 'extension\t%s\t%s\n' "$prov" "$path" >> "$(policy_file)"
  fi
  echo "set: extension $prov $path${auth:+ (credentials: $auth)}"
  echo "note: workers on $prov run this extension's code with --no-extensions otherwise; review it before trusting it"
}

_set_worker_extension() {
  [ $# -eq 2 ] || usage_die "models set worker-extension <source> on|off"
  local src="$1"
  case "$2" in on|off) ;; *) usage_die "models set worker-extension: value must be on or off" ;; esac
  [ "$2" = off ] || extension_source_valid "$src"
  _policy_remove worker-extension "$src"
  if [ "$2" = on ]; then
    printf 'worker-extension\t%s\n' "$src" >> "$(policy_file)"
    echo "set: worker-extension $src on"
    echo "note: every worker runs this extension's code; review it before trusting it"
  else
    echo "set: worker-extension $src off"
  fi
}

_set_zdr() {
  [ $# -eq 2 ] || usage_die "models set zdr <provider/model[@YYYY-MM-DD]> on|off"
  local pm="$1"
  case "$pm" in */*) ;; *) usage_die "models set zdr: use <provider/model>" ;; esac
  case "$2" in on|off) ;; *) usage_die "models set zdr: value must be on or off" ;; esac
  _policy_remove zdr "$pm"
  if [ "$2" = on ]; then
    printf 'zdr\t%s\n' "$pm" >> "$(policy_file)"
    echo "set: zdr $pm (allowed in ZDR repositories; only if its provider retains no prompts)"
  else
    echo "set: zdr $pm off"
  fi
}

_set_zdr_repo() {
  [ $# -eq 2 ] || usage_die "models set zdr-repo <name> on|off"
  local name="$1"
  case "$2" in on|off) ;; *) usage_die "models set zdr-repo: value must be on or off" ;; esac
  printf '%s' "$name" | grep -qE '^[A-Za-z0-9._/-]+$' || usage_die "models set zdr-repo: invalid name '$name'"
  name=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')
  _policy_remove zdr-repo "$name"
  if [ "$2" = on ]; then
    printf 'zdr-repo\t%s\n' "$name" >> "$(policy_file)"
    echo "set: zdr-repo $name (repositories matching it accept only zero-data-retention or local models)"
  else
    echo "set: zdr-repo $name off"
  fi
}

_models_set() {
  [ $# -ge 1 ] || usage_die "models set: missing subcommand"
  local sub="$1"; shift
  _ensure_user_policy
  case "$sub" in
    tier) _set_tier "$@" ;;
    block) _set_block "$@" ;;
    unblock) _set_unblock "$@" ;;
    local) _set_local "$@" ;;
    budget) _set_budget "$@" ;;
    failover) _set_failover "$@" ;;
    extension) _set_extension "$@" ;;
    worker-extension) _set_worker_extension "$@" ;;
    zdr) _set_zdr "$@" ;;
    zdr-repo) _set_zdr_repo "$@" ;;
    prefer-local) _set_prefer_local "$@" ;;
    auto-tiers) _set_auto_tiers "$@" ;;
    elo) _set_elo "$@" ;;
    *) usage_die "models set: unknown subcommand '$sub'" ;;
  esac
}

_models_show() {
  local f source
  f=$(policy_file)
  if [ "$f" = "$PI_PILOT_HOME/models.conf" ]; then source=user; else source=default; fi
  echo "policy: $f ($source)"
  cat "$f"
  catalog_ensure
  if [ -s "$STATE_DIR/auto-tiers" ]; then
    echo "# generated from the providers connected in Pi (off: $PROG models set auto-tiers off)"
    cat "$STATE_DIR/auto-tiers"
  fi
  echo "hard rules: */muse-spark-* blocked; free models need approval; ZDR repos: ZDR-allowlisted or local models only"
}

_models_approve() {
  [ $# -ge 1 ] || usage_die "models approve <provider/model> [--accept-risks]"
  local pm="$1"; shift
  local accept=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --accept-risks) accept=1; shift ;;
      *) usage_die "models approve: unknown option '$1'" ;;
    esac
  done
  if [ "$accept" -eq 0 ]; then
    cat <<EOF
Free hosted model $pm — risks:
  1. Prompts and code may be logged, retained, or used for training; no retention terms are known.
  2. It will never be allowed in ZDR repositories (it is not on the ZDR allowlist).
  3. Rate limits, availability, and quality can change or disappear without notice.
  4. Requests may be routed through third parties.
Approve only if the user accepted these risks for this model: pi-pilot models approve $pm --accept-risks
EOF
    return 65
  fi
  _ensure_user_policy
  local today
  today=$(date +%Y-%m-%d)
  _policy_remove approve-free "$pm"
  printf 'approve-free\t%s\t%s\n' "$pm" "$today" >> "$(policy_file)"
  echo "approved: $pm (free model; risks accepted on $today)"
}

_models_revoke() {
  [ $# -eq 1 ] || usage_die "models revoke <provider/model>"
  local pm="$1"
  _ensure_user_policy
  if ! _policy_has_approve_free "$pm"; then
    die "no approval found for $pm"
  fi
  _policy_remove approve-free "$pm"
  echo "revoked: $pm"
}

models_main() {
  local cmd="${1:-list}"
  [ "$cmd" = "" ] && cmd=list
  case "$cmd" in
    -h|--help) _models_usage; return 0 ;;
    list) shift; _models_list "$@" ;;
    --providers) shift; _models_providers "$@" ;;
    failover) shift; _models_failover "$@" ;;
    set) shift; _models_set "$@" ;;
    show) shift; _models_show "$@" ;;
    --role)
      command -v ratings_table >/dev/null 2>&1 || die "ratings library not loaded (lib/pi-pilot-ratings.sh)"
      ratings_table "$@" ;;
    suggest) shift
      command -v ratings_suggest_cli >/dev/null 2>&1 || die "ratings library not loaded (lib/pi-pilot-ratings.sh)"
      ratings_suggest_cli "$@" ;;
    approve) shift; _models_approve "$@" ;;
    revoke) shift; _models_revoke "$@" ;;
    *) usage_die "unknown models subcommand: $cmd" ;;
  esac
}
