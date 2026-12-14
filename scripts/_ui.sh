# shellcheck shell=bash
# Terminal widgets for the csk menu — sourced, not executed directly. No dependencies beyond bash.
# Widgets draw on stderr (the terminal) and leave their result in UI_CHOICE / UI_VALUE, so they
# run in the current shell. Each returns 1 when the user backs out (Esc / q / empty input).
# shellcheck disable=SC2034 # read by the scripts that source this file
UI_CHOICE=0
UI_VALUE=""
UI_PENDING="" # a key read ahead by ui_swallow_enter, handed to the next ui_key

ui_restore() { printf '\e[?25h' >&2; stty sane 2>/dev/null || true; }
# ui_init → always give the terminal back (cursor shown, sane modes), also on Ctrl+C
ui_init() {
  trap ui_restore EXIT
  trap 'ui_restore; echo >&2; exit 130' INT
}

# ui_drain → discard keys typed ahead (e.g. the Enter after "y" or after a digit pick), so they
# don't dismiss the next screen or pick in the next list
ui_drain() {
  local _k
  UI_PENDING=""
  while IFS= read -rsn1 -t 0.05 _k; do :; done
  return 0
}

# ui_swallow_enter → after a one-key answer (a digit pick, y/N), people often press Enter too.
# Eat that Enter so it doesn't pick in the next list; keep any other key for the next ui_key.
ui_swallow_enter() {
  local k=""
  if IFS= read -rsn1 -t 0.3 k && [[ -n "$k" ]]; then UI_PENDING="$k"; fi
  return 0
}

# ui_fit <text> <width> → text cut to width columns, with … when cut
ui_fit() {
  if ((${#1} <= $2)); then printf '%s' "$1"; else printf '%s…' "${1:0:$(($2 - 1))}"; fi
}

# ui_key → read one key, print: up down enter esc q 0-9 other
ui_key() {
  local k rest
  if [[ -n "$UI_PENDING" ]]; then
    k="$UI_PENDING"
  else
    IFS= read -rsn1 k || { echo esc; return; } # EOF counts as backing out
  fi
  case "$k" in
    $'\e')
      # Arrow keys send ESC [ A / ESC O A; a lone ESC is followed by nothing
      if IFS= read -rsn2 -t 0.05 rest; then
        case "$rest" in '[A' | 'OA') echo up ;; '[B' | 'OB') echo down ;; *) echo other ;; esac
      else
        echo esc
      fi
      ;;
    '') echo enter ;; # read -n1 returns an empty string for Enter
    k) echo up ;;
    j) echo down ;;
    q | Q) echo q ;;
    [0-9]) echo "$k" ;;
    *) echo other ;;
  esac
}

# ui_pick <title> <item>... → arrow keys (or j/k) move, Enter picks, a digit 1-9 picks that item,
# Esc/q backs out. Long lists scroll inside a window that fits the terminal.
ui_pick() {
  local title="$1"
  shift
  local items=("$@") n=$# cur=0 top=0 rows=24 cols=80 h i key drawn=0 hint num
  ((n > 0)) || return 1
  # Terminal size from stdin (the terminal). Not tput: inside $(...) with stderr silenced it
  # can't see the terminal and reports 24x80.
  read -r rows cols < <(stty size 2>/dev/null || echo 24 80)
  rows=$((rows - 4))
  ((rows >= 3)) || rows=3
  cols=$((cols - 1))
  ((cols >= 20)) || cols=20
  h=$((n < rows ? n : rows))
  # Every line must fit on one row: the redraw moves up exactly h+1 rows
  title="$(ui_fit "$title" "$cols")"
  for ((i = 0; i < n; i++)); do items[i]="$(ui_fit "${items[i]}" $((cols - 7)))"; done
  printf '\e[?25l' >&2
  while true; do
    ((cur >= top)) || top=$cur
    ((cur < top + h)) || top=$((cur - h + 1))
    ((drawn)) && printf '\e[%dA' "$((h + 1))" >&2 # back to the title line, redraw in place
    hint="(↑/↓ Enter · Esc back)"
    ((h == n)) || hint="($((cur + 1))/$n · ↑/↓ Enter · Esc back)"
    ((${#title} + ${#hint} + 2 <= cols)) || hint="" # no room → title only
    printf '\r\e[K\e[1m%s\e[0m  \e[2m%s\e[0m\n' "$title" "$hint" >&2
    for ((i = top; i < top + h; i++)); do
      # Only items 1-9 can be picked with a digit, so only they show a number
      if ((i < 9)); then num="$((i + 1)))"; else num="  "; fi
      if ((i == cur)); then
        printf '\r\e[K \e[7m❯ %3s %s\e[0m\n' "$num" "${items[i]}" >&2
      else
        printf '\r\e[K   %3s %s\n' "$num" "${items[i]}" >&2
      fi
    done
    drawn=1
    key="$(ui_key)"
    UI_PENDING="" # ui_key ran in a subshell: the pending key (if any) is used now
    case "$key" in
      up) cur=$(((cur - 1 + n) % n)) ;;
      down) cur=$(((cur + 1) % n)) ;;
      enter) break ;;
      esc | q) printf '\e[?25h' >&2; return 1 ;;
      [1-9]) if ((key <= n)); then cur=$((key - 1)); ui_swallow_enter; break; fi ;;
    esac
  done
  printf '\e[?25h' >&2
  # shellcheck disable=SC2034 # read by the caller
  UI_CHOICE=$cur
  UI_VALUE="${items[cur]}"
}

# ui_input <prompt> [default] → a line of text, pre-filled with the default (Enter keeps it).
# Clearing the line (Ctrl+U) and pressing Enter backs out.
ui_input() {
  local def="${2:-}"
  UI_PENDING="" # a key typed during the previous widget can't be put back into readline
  IFS= read -r -e -i "$def" -p "$1 (empty = back): " UI_VALUE || return 1
  UI_VALUE="${UI_VALUE#"${UI_VALUE%%[![:space:]]*}"}" # trim leading space
  UI_VALUE="${UI_VALUE%"${UI_VALUE##*[![:space:]]}"}" # trim trailing space
  [[ -n "$UI_VALUE" ]]
}

# ui_confirm <question> → 0 only for y/Y (default No)
ui_confirm() {
  local a=""
  if [[ -n "$UI_PENDING" ]]; then
    a="$UI_PENDING" # typed right after the previous answer (see ui_swallow_enter)
    UI_PENDING=""
    printf '%s [y/N] ' "$1" >&2
  else
    IFS= read -rsn1 -p "$1 [y/N] " a || a=""
  fi
  echo >&2
  [[ -z "$a" ]] || ui_swallow_enter
  [[ "$a" == [yY] ]]
}

# ui_pause → wait for a key before the screen is cleared
ui_pause() {
  local _k
  echo >&2
  ui_drain
  IFS= read -rsn1 -p $'\e[2mPress Enter to go back\e[0m' _k || true
  echo >&2
}
