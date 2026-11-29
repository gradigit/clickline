#!/bin/bash
# clickline installer + settings manager
# https://github.com/gradigit/clickline
#
# Usage:
#   bash install.sh           — install or reconfigure
#   bash install.sh --quota   — troubleshoot quota display
#   curl -fsSL https://raw.githubusercontent.com/gradigit/clickline/main/install.sh | bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-}")" && pwd 2>/dev/null || true)"
CONF="$HOME/.claude/clickline.conf"
STATUSLINE="$HOME/.claude/statusline.sh"
SETTINGS="$HOME/.claude/settings.json"

# ── Colors ───────────────────────────────────────────────────────────────────
_green()  { printf '\033[38;2;166;227;161m%s\033[0m' "$1"; }
_peach()  { printf '\033[38;2;250;179;135m%s\033[0m' "$1"; }
_red()    { printf '\033[38;2;243;139;168m%s\033[0m' "$1"; }
_dim()    { printf '\033[38;2;69;71;90m%s\033[0m' "$1"; }
_bold()   { printf '\033[1m%s\033[0m' "$1"; }
_ok()     { printf '  %s %s\n' "$(_green '✓')" "$1"; }
_warn()   { printf '  %s %s\n' "$(_peach '!')" "$1"; }
_fail()   { printf '  %s %s\n' "$(_red '✗')" "$1"; }

# ── Dependency check ─────────────────────────────────────────────────────────
check_deps() {
  printf '\n%s\n' "$(_bold 'Checking dependencies...')"

  local -a missing_required=()
  local -a missing_installable=()

  for dep in jq git curl; do
    if command -v "$dep" >/dev/null 2>&1; then
      _ok "$dep $(_dim '(required)')"
    else
      _fail "$dep $(_dim '(required)')"
      missing_required+=("$dep")
      missing_installable+=("$dep")
    fi
  done

  if command -v gh >/dev/null 2>&1; then
    if gh auth status >/dev/null 2>&1; then
      _ok "gh $(_dim '(optional — PR and CI features enabled)')"
    else
      _warn "gh $(_dim '(found but not authenticated — run: gh auth login)')"
    fi
  else
    _warn "gh $(_dim '(optional — needed for PR and CI features)')"
  fi

  if command -v fzf >/dev/null 2>&1; then
    _ok "fzf $(_dim '(optional — interactive selector)')"
  else
    _warn "fzf $(_dim '(optional — using numbered menu instead)')"
    missing_installable+=("fzf")
  fi

  # Offer to install missing packages via package manager
  local _pkg_mgr=""
  if command -v brew >/dev/null 2>&1; then _pkg_mgr="brew"
  elif command -v apt-get >/dev/null 2>&1; then _pkg_mgr="apt-get"
  elif command -v dnf >/dev/null 2>&1; then _pkg_mgr="dnf"
  elif command -v pacman >/dev/null 2>&1; then _pkg_mgr="pacman"
  fi

  if [ ${#missing_installable[@]} -gt 0 ] && [ -n "$_pkg_mgr" ]; then
    printf '\n%s %s\n' "$(_peach 'Missing:')" "${missing_installable[*]}"
    printf 'Install via %s? [Y/n]: ' "$_pkg_mgr"
    local answer
    read -r answer </dev/tty || true
    if [[ "${answer:-Y}" =~ ^[Yy]$ ]]; then
      for dep in "${missing_installable[@]}"; do
        printf '\n%s\n' "$(_bold "Installing $dep...")"
        local _install_ok=false
        case "$_pkg_mgr" in
          brew)    brew install "$dep" >/dev/tty 2>&1 && _install_ok=true ;;
          apt-get) sudo apt-get install -y "$dep" >/dev/tty 2>&1 && _install_ok=true ;;
          dnf)     sudo dnf install -y "$dep" >/dev/tty 2>&1 && _install_ok=true ;;
          pacman)  sudo pacman -S --noconfirm "$dep" >/dev/tty 2>&1 && _install_ok=true ;;
        esac
        if [ "$_install_ok" = "true" ]; then
          _ok "$dep installed"
        else
          _fail "$dep install failed"
        fi
      done
      # Re-check required deps after install attempts
      missing_required=()
      for dep in jq git curl; do
        if ! command -v "$dep" >/dev/null 2>&1; then
          missing_required+=("$dep")
        fi
      done
    fi
  elif [ ${#missing_required[@]} -gt 0 ]; then
    printf '\nInstall missing required dependencies and re-run.\n'
    exit 1
  fi

  if [ ${#missing_required[@]} -gt 0 ]; then
    printf '\nInstall missing required dependencies and re-run.\n'
    exit 1
  fi
}

# ── Quota troubleshooter ─────────────────────────────────────────────────────
troubleshoot_quota() {
  printf '\n%s\n\n' "$(_bold 'Checking quota setup...')"

  _step() { printf 'Step %d: %-38s' "$1" "$2"; }

  _step 1 'jq installed'
  if command -v jq >/dev/null 2>&1; then printf '%s\n' "$(_green '✓')"; else printf '%s\n' "$(_red '✗')"; _fail 'Install jq: brew install jq (or apt install jq)'; return 1; fi

  _step 2 'curl installed'
  if command -v curl >/dev/null 2>&1; then printf '%s\n' "$(_green '✓')"; else printf '%s\n' "$(_red '✗')"; _fail 'Install curl: brew install curl (or apt install curl)'; return 1; fi

  _step 3 'Claude Code credentials'
  local raw="" svc="Claude Code-credentials"
  # A session started with CLAUDE_CONFIG_DIR has its own login, stored under
  # a service suffixed with the first 8 hex chars of sha256(CLAUDE_CONFIG_DIR)
  if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    svc="$svc-$(printf '%s' "$CLAUDE_CONFIG_DIR" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -c1-8)"
  fi
  # macOS: Keychain
  raw=$(security find-generic-password -s "$svc" -w 2>/dev/null || true)
  # Linux: credentials file
  local creds="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json"
  if [ -z "$raw" ] && [ -f "$creds" ]; then
    raw=$(cat "$creds" 2>/dev/null || true)
  fi
  if [ -n "$raw" ]; then printf '%s\n' "$(_green '✓')"; else
    printf '%s\n' "$(_red '✗')"
    _fail 'Credentials not found. Sign in to Claude Code first.'
    return 1
  fi

  _step 4 'OAuth token extractable'
  local token
  token=$(echo "$raw" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null || true)
  if [ -n "$token" ]; then printf '%s\n' "$(_green '✓')"; else
    printf '%s\n' "$(_red '✗')"
    _fail 'Could not parse token from credentials.'
    _fail 'Fix: run /logout then /login in Claude Code'
    return 1
  fi

  _step 5 'API call succeeds'
  local resp
  resp=$(curl -s --max-time 5 \
    -H "Authorization: Bearer $token" \
    -H "anthropic-beta: oauth-2025-04-20" \
    "https://api.anthropic.com/api/oauth/usage" 2>/dev/null || true)

  if [ -z "$resp" ]; then
    printf '%s\n' "$(_red '✗')"
    _fail 'No response from API (network issue or timeout)'
    return 1
  fi

  local err_type err_msg
  err_type=$(echo "$resp" | jq -r '.error.type // empty' 2>/dev/null || true)
  err_msg=$(echo "$resp"  | jq -r '.error.message // empty' 2>/dev/null || true)

  if [ -n "$err_type" ]; then
    printf '%s\n' "$(_red '✗')"
    _fail "Error: $err_type — $err_msg"
    case "$err_type" in
      permission_error)
        _fail 'Fix: run /logout then /login in Claude Code to refresh token scopes' ;;
      authentication_error)
        _fail 'Fix: run /logout then /login in Claude Code' ;;
      rate_limit_error)
        _fail 'The statusline backs off automatically (up to 1h between attempts).'
        _fail 'Recent Claude Code versions pass quota to the statusline directly, so'
        _fail 'this endpoint is only a fallback — quota appears after the next response.' ;;
      *)
        _fail "Unexpected error. Check https://status.anthropic.com" ;;
    esac
    return 1
  fi

  # Either window may be null (e.g. plans without a 5-hour limit)
  if echo "$resp" | jq -e '.five_hour // .seven_day' >/dev/null 2>&1; then
    printf '%s\n' "$(_green '✓')"
  else
    printf '%s\n' "$(_red '✗')"
    _fail "Unexpected response shape. Raw: $(echo "$resp" | head -c 200)"
    return 1
  fi

  _step 6 'Usage data parseable'
  local util5 util7
  util5=$(echo "$resp" | jq -r '.five_hour.utilization // empty' 2>/dev/null || true)
  util7=$(echo "$resp" | jq -r '.seven_day.utilization // empty' 2>/dev/null || true)
  if [ -n "$util5" ] || [ -n "$util7" ]; then
    printf '%s\n' "$(_green '✓')"
    printf '\n%s\n' "$(_green 'Quota is working correctly!')"
    # utilization is already a percentage (0-100)
    if [ -n "$util5" ]; then printf '5h used: %s%%\n' "$(echo "$util5" | awk '{printf "%d", $1}')"; else printf '5h: no 5-hour limit on this plan\n'; fi
    [ -n "$util7" ] && printf '7d used: %s%%\n' "$(echo "$util7" | awk '{printf "%d", $1}')"
  else
    printf '%s\n' "$(_red '✗')"
    _fail 'No utilization in five_hour or seven_day'
  fi
}

# ── Load existing config (or defaults) ───────────────────────────────────────
load_conf() {
  SHOW_BRANCH=${SHOW_BRANCH:-true}
  SHOW_DIRTY=${SHOW_DIRTY:-true}
  SHOW_AHEAD_BEHIND=${SHOW_AHEAD_BEHIND:-false}
  SHOW_COMMIT=${SHOW_COMMIT:-false}
  SHOW_PR=${SHOW_PR:-true}
  SHOW_CI=${SHOW_CI:-false}
  SHOW_MODEL=${SHOW_MODEL:-true}
  SHOW_VERSION=${SHOW_VERSION:-false}
  SHOW_CONTEXT=${SHOW_CONTEXT:-true}
  SHOW_QUOTA=${SHOW_QUOTA:-true}
  SHOW_CACHE=${SHOW_CACHE:-true}
  SHOW_COST=${SHOW_COST:-true}
  LEADING_NEWLINE=${LEADING_NEWLINE:-false}
  LAYOUT=${LAYOUT:-path branch commit pr ci model version vim agent | context cache quota cost}
  BRANCH_MAX_CHARS=${BRANCH_MAX_CHARS:-25}
  PATH_SEGMENTS=${PATH_SEGMENTS:-2}
  PATH_LINK_TARGET=${PATH_LINK_TARGET:-finder}
  PR_CACHE_TTL=${PR_CACHE_TTL:-60}
  CI_CACHE_TTL=${CI_CACHE_TTL:-30}
  QUOTA_CACHE_TTL=${QUOTA_CACHE_TTL:-60}
  THEME=${THEME:-catppuccin-mocha}
}

# shellcheck source=/dev/null
# Temporarily disable strict mode — config may contain unquoted | in LAYOUT
set +euo pipefail
[ -f "$CONF" ] && source "$CONF" 2>/dev/null
set -euo pipefail
load_conf

# ── fzf version check (requires >= 0.40.0 for load binding) ──────────────────
fzf_ok=false
if command -v fzf >/dev/null 2>&1; then
  fzf_ver=$(fzf --version 2>/dev/null | awk '{print $1}')
  if [ -n "$fzf_ver" ]; then
    if [ "$(printf '%s\n0.40.0\n' "$fzf_ver" | sort -V | head -1)" = "0.40.0" ]; then
      fzf_ok=true
    fi
  fi
fi

# ── Preset selector ──────────────────────────────────────────────────────────
_preset_chosen=false
select_preset() {
  printf '\n%s\n\n' "$(_bold 'Choose a preset:')"

  local -a pnames=("Minimal" "Clean" "Standard" "Developer" "Full" "Custom")
  local -a pdescs=(
    "Just path + model"
    "Key info, two lines"
    "Recommended default"
    "Git + CI + vim details"
    "Everything enabled"
    "Toggle individual elements"
  )
  local -a ppreviews=(
    "path | model"
    "path branch model | context cost"
    "path branch pr model | context cache quota cost"
    "path branch commit pr ci model vim | context cache quota cost"
    "path branch commit pr ci model version vim agent | context cache quota cost"
    ""
  )

  local idx=1
  for i in 0 1 2 3 4 5; do
    local mark=""
    [ "$i" -eq 2 ] && mark=" $(_dim '(recommended)')"
    printf '  %s %-12s %s%s\n' "$(_bold "$idx.")" "${pnames[$i]}" "$(_dim "${pdescs[$i]}")" "$mark"
    [ -n "${ppreviews[$i]}" ] && _prev_layout "${ppreviews[$i]}"
    (( idx++ ))
  done

  printf '\nEnter 1-6 [3]: '
  local choice
  read -r choice </dev/tty || true
  choice=${choice:-3}

  case "$choice" in
    1) # Minimal
      SHOW_BRANCH=false; SHOW_DIRTY=true; SHOW_AHEAD_BEHIND=false
      SHOW_COMMIT=false; SHOW_PR=false; SHOW_CI=false
      SHOW_MODEL=true; SHOW_VERSION=false
      SHOW_CONTEXT=false; SHOW_QUOTA=false; SHOW_CACHE=false; SHOW_COST=false
      LAYOUT='path | model'
      _preset_chosen=true ;;
    2) # Clean
      SHOW_BRANCH=true; SHOW_DIRTY=true; SHOW_AHEAD_BEHIND=false
      SHOW_COMMIT=false; SHOW_PR=false; SHOW_CI=false
      SHOW_MODEL=true; SHOW_VERSION=false
      SHOW_CONTEXT=true; SHOW_QUOTA=false; SHOW_CACHE=false; SHOW_COST=true
      LAYOUT='path branch model | context cost'
      _preset_chosen=true ;;
    3) # Standard
      SHOW_BRANCH=true; SHOW_DIRTY=true; SHOW_AHEAD_BEHIND=false
      SHOW_COMMIT=false; SHOW_PR=true; SHOW_CI=false
      SHOW_MODEL=true; SHOW_VERSION=false
      SHOW_CONTEXT=true; SHOW_QUOTA=true; SHOW_CACHE=true; SHOW_COST=true
      LAYOUT='path branch pr model | context cache quota cost'
      _preset_chosen=true ;;
    4) # Developer
      SHOW_BRANCH=true; SHOW_DIRTY=true; SHOW_AHEAD_BEHIND=true
      SHOW_COMMIT=true; SHOW_PR=true; SHOW_CI=true
      SHOW_MODEL=true; SHOW_VERSION=false
      SHOW_CONTEXT=true; SHOW_QUOTA=true; SHOW_CACHE=true; SHOW_COST=true
      LAYOUT='path branch commit pr ci model vim | context cache quota cost'
      _preset_chosen=true ;;
    5) # Full
      SHOW_BRANCH=true; SHOW_DIRTY=true; SHOW_AHEAD_BEHIND=true
      SHOW_COMMIT=true; SHOW_PR=true; SHOW_CI=true
      SHOW_MODEL=true; SHOW_VERSION=true
      SHOW_CONTEXT=true; SHOW_QUOTA=true; SHOW_CACHE=true; SHOW_COST=true
      LAYOUT='path branch commit pr ci model version vim agent | context cache quota cost'
      _preset_chosen=true ;;
    6) # Custom — will run select_features + select_layout
      _preset_chosen=false ;;
  esac
}

# ── Options selector ────────────────────────────────────────────────────────
select_options() {
  printf '\n%s\n' "$(_bold 'Advanced options (Enter to keep defaults):')"

  printf '  Branch max chars [%s]: ' "$BRANCH_MAX_CHARS"
  local _v; read -r _v </dev/tty || true
  [ -n "$_v" ] && [[ "$_v" =~ ^[0-9]+$ ]] && BRANCH_MAX_CHARS="$_v"

  printf '  Path segments to show [%s]: ' "$PATH_SEGMENTS"
  read -r _v </dev/tty || true
  [ -n "$_v" ] && [[ "$_v" =~ ^[0-9]+$ ]] && PATH_SEGMENTS="$_v"

  printf '  Leading blank line before statusline? (true/false) [%s]: ' "$LEADING_NEWLINE"
  read -r _v </dev/tty || true
  [[ "$_v" =~ ^(true|false)$ ]] && LEADING_NEWLINE="$_v"

  printf '  Cache TTL seconds — PR [%s] CI [%s] Quota [%s]: ' "$PR_CACHE_TTL" "$CI_CACHE_TTL" "$QUOTA_CACHE_TTL"
  local _ttls; read -r _ttls </dev/tty || true
  if [ -n "$_ttls" ]; then
    local _t1 _t2 _t3
    read -r _t1 _t2 _t3 <<< "$_ttls"
    [ -n "$_t1" ] && [[ "$_t1" =~ ^[0-9]+$ ]] && PR_CACHE_TTL="$_t1"
    [ -n "$_t2" ] && [[ "$_t2" =~ ^[0-9]+$ ]] && CI_CACHE_TTL="$_t2"
    [ -n "$_t3" ] && [[ "$_t3" =~ ^[0-9]+$ ]] && QUOTA_CACHE_TTL="$_t3"
  fi
}

# ── Feature selector ─────────────────────────────────────────────────────────
select_features() {
  printf '\n%s\n' "$(_bold 'Select statusline elements:')"

  # Item format: VAR_NAME<tab>Label  ($'...' gives real tab)
  local -a items=(
    $'SHOW_BRANCH\tBranch → GitHub'
    $'SHOW_DIRTY\tDirty indicator (·N modified files)'
    $'SHOW_AHEAD_BEHIND\tAhead/Behind (↑N ↓N commits)'
    $'SHOW_COMMIT\tCommit hash → GitHub commit'
    $'SHOW_PR\tPR link (#N or New PR) — requires gh'
    $'SHOW_CI\tCI status (✓ ✗ ⋯) — requires gh'
    $'SHOW_MODEL\tModel name → Anthropic docs'
    $'SHOW_VERSION\tClaude Code version → GitHub releases'
    $'SHOW_CONTEXT\tContext window percentage'
    $'SHOW_QUOTA\tQuota (5h + 7d usage)'
    $'SHOW_CACHE\tPrompt cache (time to expiry + hit %)'
    $'SHOW_COST\tSession cost → transcript'
    $'LEADING_NEWLINE\tBlank line before statusline'
  )

  if [ "$fzf_ok" = "true" ]; then
    # Build pre-select actions for currently-enabled items
    local preselect=""
    local idx=1
    for item in "${items[@]}"; do
      varname=$(printf '%s' "$item" | cut -f1)
      val=$(eval "echo \"\${$varname}\"")
      if [ "$val" = "true" ]; then
        preselect="${preselect}${preselect:++}pos($idx)+select"
      fi
      (( idx++ ))
    done

    local bind_str="load:${preselect:-deselect-all}"

    local selected
    selected=$(printf '%s\n' "${items[@]}" | \
      fzf --multi --ansi \
        --header=$'Space to toggle, Enter to confirm\nCurrently selected = enabled' \
        --bind "$bind_str" \
        --bind 'space:toggle' \
        --with-nth 2.. \
        --delimiter $'\t' \
        --height 40% --border 2>/dev/tty) || true

    # Reset all to false, then enable selected
    for item in "${items[@]}"; do
      varname=$(printf '%s' "$item" | cut -f1)
      eval "$varname=false"
    done
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      varname=$(printf '%s' "$line" | cut -f1)
      eval "$varname=true"
    done <<< "$selected"
  else
    # Numbered fallback
    printf '\n%s\n\n' "$(_dim 'Space-separated numbers to toggle, Enter to keep:')"
    local idx=1
    for item in "${items[@]}"; do
      varname=$(printf '%s' "$item" | cut -f1)
      label=$(printf '%s' "$item" | cut -f2)
      val=$(eval "echo \"\${$varname}\"")
      local mark; [ "$val" = "true" ] && mark="$(_green '[x]')" || mark="$(_dim '[ ]')"
      printf '%s %2d. %s\n' "$mark" "$idx" "$label"
      (( idx++ ))
    done
    printf '\nEnter numbers to toggle (e.g. 3 5 9), or Enter to keep: '
    local input_nums
    read -r input_nums </dev/tty || true
    if [ -n "$input_nums" ]; then
      for n in $input_nums; do
        if [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] && [ "$n" -le "${#items[@]}" ]; then
          local i=$(( n - 1 ))
          varname=$(printf '%s' "${items[$i]}" | cut -f1)
          val=$(eval "echo \"\${$varname}\"")
          [ "$val" = "true" ] && eval "$varname=false" || eval "$varname=true"
        fi
      done
    fi
  fi
}

# ── Path link target ─────────────────────────────────────────────────────────
select_path_target() {
  printf '\n%s\n' "$(_bold 'Cmd+click on directory path opens:')"
  printf '  1. Finder %s\n'    "$( [ "$PATH_LINK_TARGET" = "finder" ] && _dim '(current)' || true)"
  printf '  2. VS Code %s\n'   "$( [ "$PATH_LINK_TARGET" = "vscode" ] && _dim '(current)' || true)"
  printf '  3. Cursor %s\n'    "$( [ "$PATH_LINK_TARGET" = "cursor" ] && _dim '(current)' || true)"
  printf '  4. Nothing %s\n'   "$( [ "$PATH_LINK_TARGET" = "none"   ] && _dim '(current)' || true)"

  local default_num=1
  case "$PATH_LINK_TARGET" in
    finder) default_num=1 ;;
    vscode) default_num=2 ;;
    cursor) default_num=3 ;;
    none)   default_num=4 ;;
  esac

  printf '\nEnter choice [%d]: ' "$default_num"
  local choice
  read -r choice </dev/tty || true
  choice=${choice:-$default_num}
  case "$choice" in
    1) PATH_LINK_TARGET=finder ;;
    2) PATH_LINK_TARGET=vscode ;;
    3) PATH_LINK_TARGET=cursor ;;
    4) PATH_LINK_TARGET=none ;;
  esac
}

# ── Theme selector ────────────────────────────────────────────────────────────
select_theme() {
  printf '\n%s\n' "$(_bold 'Color theme:')"

  local -a theme_names=(
    catppuccin-mocha catppuccin-frappe catppuccin-latte
    dracula tokyo-night gruvbox-dark nord solarized-dark one-dark rose-pine
  )
  local -a theme_descs=(
    "Pastel dark (default)"
    "Pastel mid-tone"
    "Pastel light"
    "High contrast dark"
    "Cool blue dark"
    "Warm retro dark"
    "Arctic blue dark"
    "Classic low-contrast"
    "Atom-inspired dark"
    "Soft elegant dark"
  )

  local default_idx=1
  local idx=1
  for tn in "${theme_names[@]}"; do
    local cur=""
    [ "$tn" = "$THEME" ] && { cur="$(_dim ' (current)')"; default_idx=$idx; }
    printf '  %s %2d. %-22s %s%s\n' "$(_bold '')" "$idx" "$tn" "${theme_descs[$(( idx - 1 ))]}" "$cur"
    (( idx++ ))
  done

  printf '\nEnter 1-%d or Enter to keep [%d]: ' "${#theme_names[@]}" "$default_idx"
  local choice
  read -r choice </dev/tty || true
  choice=${choice:-$default_idx}
  if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#theme_names[@]}" ]; then
    THEME="${theme_names[$(( choice - 1 ))]}"
  fi
}

# ── Layout preview (plain text, bash 3.2 compatible) ─────────────────────────
_prev_layout() {
  local layout="$1"
  _ph() {
    case "$1" in
      path)    printf '%s' "~/src" ;;
      branch)  printf '%s' "main·2" ;;
      commit)  printf '%s' "abc1234" ;;
      pr)      printf '%s' "#42" ;;
      ci)      printf '%s' "✓" ;;
      model)   printf '%s' "Sonnet 4.6" ;;
      version) printf '%s' "v1.3.0" ;;
      vim)     printf '%s' "VIM N" ;;
      agent)   printf '%s' "agent" ;;
      context) printf '%s' "45%/200K" ;;
      quota)   printf '%s' "82%·45%" ;;
      cost)    printf '%s' '$4' ;;
    esac
  }
  local lnum=1 first=true prev=""
  printf '   Line %d: ' "$lnum"
  for tok in $layout; do
    if [ "$tok" = "|" ]; then
      printf '\n   Line %d: ' "$(( ++lnum ))"
      first=true; prev=""; continue
    fi
    local val; val=$(_ph "$tok")
    [ -z "$val" ] && continue
    if [ "$first" = "false" ]; then
      [ "$tok" = "branch" ] && [ "$prev" = "path" ] && printf ' · ' || printf ' │ '
    fi
    printf '%s' "$val"
    first=false; prev="$tok"
  done
  printf '\n'
}

# ── Layout selector ───────────────────────────────────────────────────────────
select_layout() {
  printf '\n%s\n' "$(_bold 'Statusline layout:')"
  printf '%s\n\n' "$(_dim 'Elements: path branch commit pr ci model version vim agent context cache quota cost  |=line break')"

  local -a plabels=(
    "Default    2 lines — git/model top, metrics bottom"
    "Compact    1 line  — everything"
    "Flipped    2 lines — metrics top, git/model bottom"
  )
  local -a pvalues=(
    "path branch commit pr ci model version vim agent | context cache quota cost"
    "path branch commit pr ci model version vim agent context cache quota cost"
    "context cache quota cost | path branch commit pr ci model version vim agent"
  )

  local cur="${LAYOUT:-${pvalues[0]}}"
  local i
  for i in 0 1 2; do
    printf '  %s %s\n' "$(_bold "$(( i + 1 )).")" "${plabels[$i]}"
    _prev_layout "${pvalues[$i]}"
    printf '\n'
  done

  printf '  %s\n' "$(_bold 'Current:')"
  printf '  %s\n' "$(_dim "$cur")"
  _prev_layout "$cur"

  printf '\n  %s' "Enter 1-3, a custom layout, or Enter to keep: "
  local input
  read -r input </dev/tty || true

  local _valid_elements="path branch commit pr ci model version vim agent context cache quota cost"
  case "$input" in
    1|2|3) LAYOUT="${pvalues[$(( input - 1 ))]}" ;;
    "")    ;; # keep
    *)
      local _bad=false _tok
      for _tok in $input; do
        if [ "$_tok" != "|" ] && [[ " $_valid_elements " != *" $_tok "* ]]; then
          _warn "Unknown element '$_tok' — layout unchanged"
          _bad=true; break
        fi
      done
      if [ "$_bad" = "false" ]; then
        LAYOUT="$input"
        printf '\n  Preview:\n'
        _prev_layout "$LAYOUT"
      fi ;;
  esac
}

# ── Write config ─────────────────────────────────────────────────────────────
write_conf() {
  mkdir -p "$(dirname "$CONF")"
  cat > "$CONF" << EOF
# clickline config — generated $(date '+%Y-%m-%d')
# Run install.sh again to change settings
# Changes take effect on the next Claude Code response

# ── Features ──────────────────────────────────────────────────────────────────
SHOW_BRANCH=${SHOW_BRANCH}
SHOW_DIRTY=${SHOW_DIRTY}
SHOW_AHEAD_BEHIND=${SHOW_AHEAD_BEHIND}
SHOW_COMMIT=${SHOW_COMMIT}
SHOW_PR=${SHOW_PR}
SHOW_CI=${SHOW_CI}
SHOW_MODEL=${SHOW_MODEL}
SHOW_VERSION=${SHOW_VERSION}
SHOW_CONTEXT=${SHOW_CONTEXT}
SHOW_QUOTA=${SHOW_QUOTA}
SHOW_CACHE=${SHOW_CACHE}
SHOW_COST=${SHOW_COST}
LEADING_NEWLINE=${LEADING_NEWLINE}
LAYOUT='${LAYOUT}'

# ── Options ───────────────────────────────────────────────────────────────────
BRANCH_MAX_CHARS=${BRANCH_MAX_CHARS}
PATH_SEGMENTS=${PATH_SEGMENTS}
PATH_LINK_TARGET=${PATH_LINK_TARGET}
PR_CACHE_TTL=${PR_CACHE_TTL}
CI_CACHE_TTL=${CI_CACHE_TTL}
QUOTA_CACHE_TTL=${QUOTA_CACHE_TTL}
THEME=${THEME}
EOF
  printf '\n%s\n' "$(_green "Config written to $CONF")"
}

# ── Install statusline.sh + configure.py ─────────────────────────────────────
install_script() {
  mkdir -p "$(dirname "$STATUSLINE")"
  if [ -f "$SCRIPT_DIR/statusline.sh" ]; then
    cp "$SCRIPT_DIR/statusline.sh" "$STATUSLINE"
  else
    curl -fsSL "https://raw.githubusercontent.com/gradigit/clickline/main/statusline.sh" \
      -o "$STATUSLINE" 2>/dev/null
  fi
  chmod +x "$STATUSLINE"

  # Install configure.py if present
  local CONFIGURE="$HOME/.claude/clickline-configure.py"
  if [ -f "$SCRIPT_DIR/configure.py" ]; then
    cp "$SCRIPT_DIR/configure.py" "$CONFIGURE"
  elif command -v curl >/dev/null 2>&1; then
    curl -fsSL "https://raw.githubusercontent.com/gradigit/clickline/main/configure.py" \
      -o "$CONFIGURE" 2>/dev/null || true
  fi

  # Install clickline-custom skill if present
  if [ -f "$SCRIPT_DIR/skills/clickline-custom/SKILL.md" ]; then
    mkdir -p "$HOME/.claude/skills/clickline-custom"
    cp "$SCRIPT_DIR/skills/clickline-custom/SKILL.md" "$HOME/.claude/skills/clickline-custom/SKILL.md"
  fi
}

# ── Update ~/.claude/settings.json ───────────────────────────────────────────
update_settings() {
  local cmd="/bin/bash ${STATUSLINE}"
  local tmp
  tmp=$(mktemp)
  if [ -f "$SETTINGS" ]; then
    jq --arg cmd "$cmd" \
      '.statusLine = {"type":"command","command":$cmd,"timeout":5000}' \
      "$SETTINGS" > "$tmp" && mv "$tmp" "$SETTINGS"
  else
    printf '{"statusLine":{"type":"command","command":"%s","timeout":5000}}\n' \
      "$cmd" > "$SETTINGS"
  fi
  printf '%s\n' "$(_green "Settings updated: $SETTINGS")"
}

# ── Detect mode ───────────────────────────────────────────────────────────────
if [ "${1:-}" = "--quota" ]; then
  troubleshoot_quota
  exit 0
fi

already_installed=false
if [ -f "$SETTINGS" ] && jq -e '.statusLine.command' "$SETTINGS" 2>/dev/null | grep -q 'statusline.sh'; then
  already_installed=true
fi

printf '\n'
if [ "$already_installed" = "true" ]; then
  printf '%s\n' "$(_bold 'clickline is already installed — reconfiguring')"
else
  printf '%s\n' "$(_bold 'Installing clickline')"
fi

# Always install the scripts first (statusline.sh + configure.py)
check_deps
install_script
update_settings

# ── Try TUI (Python + Textual) ────────────────────────────────────────────────
# ── Try TUI (Python + Textual) ────────────────────────────────────────────────
CONFIGURE="$HOME/.claude/clickline-configure.py"
_tui_cmd=""
if [ -f "$CONFIGURE" ] && command -v python3 >/dev/null 2>&1; then
  if python3 -c "import textual" >/dev/null 2>&1; then
    _tui_cmd="python3"
  else
    # Install uv if missing, then use uv run --with textual
    if ! command -v uv >/dev/null 2>&1; then
      printf '\n%s\n' "$(_peach 'Installing uv (Python package manager)...')"
      if curl -LsSf https://astral.sh/uv/install.sh 2>/dev/null | sh >/dev/tty 2>&1; then
        export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
        _ok "uv installed"
      else
        _fail "uv install failed"
      fi
    fi
    if command -v uv >/dev/null 2>&1; then
      _tui_cmd="uv run --with textual python3"
    fi
  fi
fi

_wizard_done=false
if [ -n "$_tui_cmd" ]; then
  printf '\n%s\n' "$(_green 'Launching configuration TUI...')"
  if $_tui_cmd "$CONFIGURE" </dev/tty; then
    _wizard_done=true
  else
    printf '\n%s\n' "$(_dim 'TUI failed — falling back to text wizard')"
  fi
else
  printf '\n%s\n' "$(_dim 'TUI not available — using text wizard')"
fi

if [ "$_wizard_done" = "false" ]; then
  select_preset
  if [ "$_preset_chosen" = "false" ]; then
    select_features
    select_layout
  fi
  select_path_target
  select_theme
  select_options

  # Show final preview
  printf '\n%s\n' "$(_bold 'Preview:')"
  _prev_layout "$LAYOUT"

  write_conf
fi

printf '\n%s\n' "$(_bold 'Done!')"
if [ "$already_installed" = "true" ]; then
  printf 'Changes take effect on the next Claude Code response.\n\n'
else
  printf 'The statusline will appear at the bottom of your Claude Code terminal.\n'
  printf 'Run %s to reconfigure at any time.\n\n' "$(_dim 'bash install.sh')"
fi
printf '  %s — quota troubleshooter\n\n' "$(_dim 'bash install.sh --quota')"
