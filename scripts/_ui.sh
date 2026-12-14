# shellcheck shell=bash
# Terminal widgets for the csk menu — sourced, not executed directly. No dependencies beyond bash.
# Widgets draw on stderr (the terminal) and leave their result in UI_CHOICE / UI_VALUE, so they
# run in the current shell. Each returns 1 when the user backs out (Esc / q / empty input).
# shellcheck disable=SC2034 # read by the scripts that source this file
UI_CHOICE=0
UI_VALUE=""

ui_restore() { printf '\e[?25h' >&2; stty sane 2>/dev/null || true; }
# ui_init → always give the terminal back (cursor shown, sane modes), also on Ctrl+C
ui_init() {
  trap ui_restore EXIT
  trap 'ui_restore; echo >&2; exit 130' INT
}

# ui_key → read one key, print: up down enter esc q 0-9 other
ui_key() {
  local k rest
  IFS= read -rsn1 k || { echo esc; return; } # EOF counts as backing out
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
  local items=("$@") n=$# cur=0 top=0 rows h i key drawn=0
  ((n > 0)) || return 1
  rows=$(($(tput lines 2>/dev/null || echo 24) - 4))
  ((rows >= 3)) || rows=3
  h=$((n < rows ? n : rows))
  printf '\e[?25l' >&2
  while true; do
    ((cur >= top)) || top=$cur
    ((cur < top + h)) || top=$((cur - h + 1))
    ((drawn)) && printf '\e[%dA' "$((h + 1))" >&2 # back to the title line, redraw in place
    if ((h < n)); then
      printf '\r\e[K\e[1m%s\e[0m  \e[2m(%d/%d · ↑/↓ Enter · Esc back)\e[0m\n' "$title" "$((cur + 1))" "$n" >&2
    else
      printf '\r\e[K\e[1m%s\e[0m  \e[2m(↑/↓ Enter · Esc back)\e[0m\n' "$title" >&2
    fi
    for ((i = top; i < top + h; i++)); do
      if ((i == cur)); then
        printf '\r\e[K \e[7m❯ %2d) %s\e[0m\n' "$((i + 1))" "${items[i]}" >&2
      else
        printf '\r\e[K   %2d) %s\n' "$((i + 1))" "${items[i]}" >&2
      fi
    done
    drawn=1
    key="$(ui_key)"
    case "$key" in
      up) cur=$(((cur - 1 + n) % n)) ;;
      down) cur=$(((cur + 1) % n)) ;;
      enter) break ;;
      esc | q) printf '\e[?25h' >&2; return 1 ;;
      [1-9]) if ((key <= n)); then cur=$((key - 1)); break; fi ;;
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
  IFS= read -r -e -i "$def" -p "$1 (empty = back): " UI_VALUE || return 1
  UI_VALUE="${UI_VALUE#"${UI_VALUE%%[![:space:]]*}"}" # trim leading space
  UI_VALUE="${UI_VALUE%"${UI_VALUE##*[![:space:]]}"}" # trim trailing space
  [[ -n "$UI_VALUE" ]]
}

# ui_confirm <question> → 0 only for y/Y (default No)
ui_confirm() {
  local a=""
  IFS= read -rsn1 -p "$1 [y/N] " a || a=""
  echo >&2
  [[ "$a" == [yY] ]]
}

# ui_pause → wait for a key before the screen is cleared
ui_pause() {
  local _k
  echo >&2
  IFS= read -rsn1 -p $'\e[2mPress Enter to go back\e[0m' _k || true
  echo >&2
}
