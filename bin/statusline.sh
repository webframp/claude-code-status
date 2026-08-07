#!/usr/bin/env bash
# claude-code-status: a self-contained Claude Code statusLine renderer.
# Reads statusline JSON on stdin, prints a 2-line status.
# See README.md for install instructions and a field-by-field breakdown.
set -euo pipefail

input="$(cat)"

# Never let a malformed/empty stdin payload abort the whole render under
# `set -e` — a failed jq call degrades to an empty field, not a crash.
get() { jq -r "$1" <<<"$input" 2>/dev/null || true; }

# Validate a value looks like a plain non-negative integer before doing any
# arithmetic with it; anything else (a JSON float like "170000.0", garbage,
# empty) becomes 0 rather than aborting the script under `set -e`.
to_int() {
  local v="${1%.*}"
  if [[ "$v" =~ ^[0-9]+$ ]]; then
    # Strip leading zeros — bash's $(( )) treats a leading-zero numeral as
    # octal, and a value like "009" would throw "value too great for base".
    v="${v#"${v%%[!0]*}"}"
    [ -z "$v" ] && v=0
    printf '%s' "$v"
  else
    printf '0'
  fi
}

# --- line 1 fields ---
cwd="$(get '.workspace.current_dir // .cwd // empty')"
session_id="$(get '.session_id // empty')"
model="$(get '.model.display_name // empty')"

# cwd: collapse $HOME -> ~, keep only the last two path segments.
home="${HOME:-}"
if [ -n "$cwd" ]; then
  disp_cwd="$cwd"
  [ -n "$home" ] && disp_cwd="${cwd/#$home/~}"
  proj="$(printf '%s' "$disp_cwd" | awk -F/ '{
    n=NF
    if (n<=2) { print $0 }
    else      { print $(n-1)"/"$n }
  }')"
else
  proj="."
fi

# Git branch (empty if not a repo or git unavailable).
branch=""
if [ -n "$cwd" ] && command -v git >/dev/null 2>&1; then
  branch="$(git -C "$cwd" symbolic-ref --short HEAD 2>/dev/null \
        || git -C "$cwd" rev-parse --short HEAD 2>/dev/null \
        || true)"
fi

# Session-deterministic color (which-claude-code palette) for telling
# parallel sessions apart across tmux panes.
palette=(39 45 51 82 118 147 159 171 183 203 208 214 220 135 213 48 75 105 165 198)
if [ -n "$session_id" ] && command -v cksum >/dev/null 2>&1; then
  hash_dec="$(printf '%s' "$session_id" | cksum | awk '{print $1}')"
  idx=$(( hash_dec % ${#palette[@]} ))
  session_color=${palette[$idx]}
else
  session_color=250
fi

# --- swamp (https://github.com/webframp/swamp) integration ---
# Detect a swamp repo by walking up from cwd looking for .swamp.yaml, the
# same way git walks up looking for .git. Cheap: just stat calls, no swamp
# invocation yet.
swamp_root=""
if [ -n "$cwd" ]; then
  dir="$cwd"
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if [ -f "$dir/.swamp.yaml" ]; then
      swamp_root="$dir"
      break
    fi
    [ "$dir" = "/" ] && break
    dir="$(dirname "$dir")"
  done
fi

# `swamp run history --active --json` takes ~1s — far too slow to shell out
# to on every statusline render. Cache the result per swamp root with a short
# TTL, and refresh it in the background (never block this render on it).
swamp_active_summary=""
if [ -n "$swamp_root" ] && command -v swamp >/dev/null 2>&1; then
  CACHE_DIR="${TMPDIR:-/tmp}/claude-code-status"
  mkdir -p "$CACHE_DIR" 2>/dev/null || true
  root_hash="$(printf '%s' "$swamp_root" | cksum | awk '{print $1}')"
  cache_file="$CACHE_DIR/swamp-active-$root_hash.json"
  CACHE_TTL=20

  now_epoch="$(date +%s 2>/dev/null || echo 0)"
  cache_age=999999
  if [ -f "$cache_file" ]; then
    cache_mtime="$(stat -c %Y "$cache_file" 2>/dev/null || stat -f %m "$cache_file" 2>/dev/null || echo 0)"
    cache_age=$(( now_epoch - cache_mtime ))
  fi

  # Lockfile (mkdir is atomic) so a slow/hung `swamp` under heavy render
  # frequency, or several concurrent sessions in the same repo, can't pile
  # up unbounded background processes all racing to write the same cache.
  # Stale-lock cleanup: if the holder was killed without cleaning up (e.g.
  # -9), a lock older than the `timeout` ceiling below is abandoned.
  lock_dir="$cache_file.lock"
  if [ -d "$lock_dir" ]; then
    lock_mtime="$(stat -c %Y "$lock_dir" 2>/dev/null || stat -f %m "$lock_dir" 2>/dev/null || echo 0)"
    lock_age=$(( now_epoch - lock_mtime ))
    [ "$lock_age" -gt 30 ] && rm -rf "$lock_dir" 2>/dev/null || true
  fi
  if [ "$cache_age" -gt "$CACHE_TTL" ] && mkdir "$lock_dir" 2>/dev/null; then
    (
      trap 'rm -rf "$lock_dir"' EXIT
      tmp_file="$cache_file.tmp.$$"
      if cd "$swamp_root" 2>/dev/null \
        && timeout 5 swamp run history --active --json > "$tmp_file" 2>/dev/null \
        && jq empty "$tmp_file" >/dev/null 2>&1; then
        mv "$tmp_file" "$cache_file"
      else
        rm -f "$tmp_file"
      fi
    ) >/dev/null 2>&1 &
    disown 2>/dev/null || true
  fi

  if [ -f "$cache_file" ] && jq empty "$cache_file" >/dev/null 2>&1; then
    names="$(jq -r '[.runs[].workflowName] | join(", ")' "$cache_file" 2>/dev/null || true)"
    count_raw="$(jq -r '.runs | length' "$cache_file" 2>/dev/null || true)"
    count="$(to_int "$count_raw")"
    if [ "$count" -gt 0 ]; then
      # Keep it short: first two workflow names, "+N more" beyond that.
      shown="$(printf '%s' "$names" | cut -d, -f1-2)"
      extra=$(( count - 2 ))
      [ "$extra" -gt 0 ] && shown="${shown}, +${extra} more"
      swamp_active_summary="${count} running: ${shown}"
    fi
  fi
fi

ctx_used="$(get '.context_window.used_percentage // empty')"
ctx_in_tok="$(get '.context_window.total_input_tokens // empty')"
ctx_out_tok="$(get '.context_window.total_output_tokens // empty')"
ctx_exceeds_200k="$(get '.exceeds_200k_tokens // false')"

five_pct="$(get '.rate_limits.five_hour.used_percentage // empty')"
week_pct="$(get '.rate_limits.seven_day.used_percentage // empty')"

# --- line 2 fields ---
perm_mode="$(get '.permissionMode // .permission_mode // empty')"
vim_mode="$(get '.vim.mode // empty')"

# --- colors (dim-friendly ANSI) ---
RESET=$'\033[0m'
GREEN=$'\033[32m'
YELLOW=$'\033[33m'
RED=$'\033[31m'
DIM=$'\033[2m'
SESSFG=$'\033[38;5;'"${session_color}"'m'

color_for_pct() {
  local i
  i="$(to_int "${1:-0}")"
  if [ "$i" -ge 80 ]; then
    echo "$RED"
  elif [ "$i" -ge 50 ]; then
    echo "$YELLOW"
  else
    echo "$GREEN"
  fi
}

# ctx coloring is pinned to a fixed 200k-token budget (not the model's actual
# context_window_size, which may be 1M) — staying under 200k tokens is the
# recommended ceiling regardless of how large the window technically is.
CTX_BUDGET=200000
color_for_tokens() {
  local tok
  tok="$(to_int "${1:-0}")"
  if [ "$tok" -ge $((CTX_BUDGET * 8 / 10)) ]; then
    echo "$RED"
  elif [ "$tok" -ge $((CTX_BUDGET / 2)) ]; then
    echo "$YELLOW"
  else
    echo "$GREEN"
  fi
}

# Block-bar scaled against the fixed 200k budget, not the window size.
bar_tokens() {
  local tok width i
  tok="$(to_int "${1:-0}")" width="${2:-8}"
  i="$tok"
  local scaled=$(( i * width / CTX_BUDGET ))
  [ "$scaled" -gt "$width" ] && scaled="$width"
  local filled="$scaled" empty=$(( width - scaled ))
  local color
  color="$(color_for_tokens "$tok")"
  local out="$color"
  local n=0
  while [ "$n" -lt "$filled" ]; do out="${out}█"; n=$((n+1)); done
  out="${out}${DIM}"
  n=0
  while [ "$n" -lt "$empty" ]; do out="${out}░"; n=$((n+1)); done
  out="${out}${RESET}"
  echo "$out"
}

fmt_tokens() {
  local tok
  tok="$(to_int "${1:-0}")"
  if [ "$tok" -ge 1000 ]; then
    printf '%dk' $(( tok / 1000 ))
  else
    printf '%d' "$tok"
  fi
}

# Render a mini block-bar of given width for a percentage (0-100).
bar() {
  local pct width i
  pct="${1:-0}" width="${2:-10}"
  i="$(to_int "$pct")"
  [ "$i" -gt 100 ] && i=100
  local filled=$(( i * width / 100 ))
  local empty=$(( width - filled ))
  local color
  color="$(color_for_pct "$i")"
  local out="$color"
  local n=0
  while [ "$n" -lt "$filled" ]; do out="${out}█"; n=$((n+1)); done
  out="${out}${DIM}"
  n=0
  while [ "$n" -lt "$empty" ]; do out="${out}░"; n=$((n+1)); done
  out="${out}${RESET}"
  echo "$out"
}

round() {
  # Round a possibly-decimal percentage to the nearest int for display.
  # Capture printf's output separately from its exit status — on failure it
  # can write a partial "0" to stdout before failing, which would otherwise
  # get concatenated with the to_int() fallback (e.g. "0garbage").
  local v="${1:-0}" out
  if out="$(printf '%.0f' "$v" 2>/dev/null)"; then
    printf '%s' "$out"
  else
    to_int "$v"
  fi
}

# Claude Code pre-rounds used_percentage, so anything under 0.5% arrives as
# literal 0 — show "<1%" instead so a freshly-reset window doesn't look broken.
fmt_pct() {
  local n
  n="$(round "$1")"
  if [ "$n" = "0" ]; then
    printf '<1%%'
  else
    printf '%s%%' "$n"
  fi
}

# --- build line 1 ---
branch_seg=""
[ -n "$branch" ] && branch_seg=" ${DIM}(${branch})${RESET}"

line1="${SESSFG}➜${RESET} ${proj}${branch_seg}"
[ -n "$swamp_root" ] && line1="${line1} 🐸"
[ -n "$model" ] && line1="${line1} ${DIM}[${model}]${RESET}"

if [ -n "$ctx_in_tok" ] && [ -n "$ctx_out_tok" ]; then
  ctx_total_tok=$(( $(to_int "$ctx_in_tok") + $(to_int "$ctx_out_tok") ))
  ctx_label="$(fmt_tokens "$ctx_total_tok")/200k"
  [ "$ctx_exceeds_200k" = "true" ] && ctx_label="${ctx_label} ⚠"
  line1="${line1} ${DIM}[ctx:${RESET}$(bar_tokens "$ctx_total_tok" 8)${DIM} ${ctx_label}]${RESET}"
elif [ -n "$ctx_used" ]; then
  line1="${line1} ${DIM}[ctx:${RESET}$(bar "$ctx_used" 8)${DIM} $(fmt_pct "$ctx_used")]${RESET}"
fi

right=""
if [ -n "$five_pct" ]; then
  right="${right}${DIM}[5h:${RESET}$(bar "$five_pct" 8)${DIM} $(fmt_pct "$five_pct")]${RESET} "
fi
if [ -n "$week_pct" ]; then
  right="${right}${DIM}[7d:${RESET}$(bar "$week_pct" 8)${DIM} $(fmt_pct "$week_pct")]${RESET}"
fi

if [ -n "$right" ]; then
  printf '%s   %s\n' "$line1" "$right"
else
  printf '%s\n' "$line1"
fi

# --- build line 2: permission mode + active agent/task count ---
line2parts=()

if [ -n "$perm_mode" ] && [ "$perm_mode" != "null" ]; then
  case "$perm_mode" in
    plan) icon="⏸" ;;
    acceptEdits) icon="⏵" ;;
    bypassPermissions) icon="⏵⏵" ;;
    *) icon="●" ;;
  esac
  line2parts+=("${DIM}${icon} ${perm_mode} mode${RESET}")
fi

if [ -n "$vim_mode" ] && [ "$vim_mode" != "null" ]; then
  line2parts+=("${DIM}vim:${vim_mode}${RESET}")
fi

if [ "${#line2parts[@]}" -gt 0 ]; then
  out=""
  for i in "${!line2parts[@]}"; do
    if [ "$i" -eq 0 ]; then
      out="${line2parts[$i]}"
    else
      out="${out} ${DIM}·${RESET} ${line2parts[$i]}"
    fi
  done
  printf '%s\n' "$out"
fi

# --- build line 3: active swamp workflows, only when there are any ---
if [ -n "$swamp_active_summary" ]; then
  printf '%s🐸 %s%s\n' "$DIM" "$swamp_active_summary" "$RESET"
fi
