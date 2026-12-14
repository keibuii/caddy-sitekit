#!/usr/bin/env bash
# Self-test for scripts/_ui.sh, driven by tools/menu-test.py (not shipped).
# Usage: tools/ui-selftest.sh            # runs every case, exit 1 on the first failure
#        tools/ui-selftest.sh <case>     # inner mode: run one widget call in the pty
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"

if [[ $# -eq 1 ]]; then
  # shellcheck source=scripts/_ui.sh
  source "$root/scripts/_ui.sh"
  ui_init
  case "$1" in
    pick)
      if ui_pick Fruit apple banana cherry; then echo "picked=$UI_CHOICE:$UI_VALUE"; else echo "pick-cancelled"; fi ;;
    input)
      if ui_input Name def; then echo "input=$UI_VALUE"; else echo "input-cancelled"; fi ;;
    confirm)
      if ui_confirm "Sure?"; then echo confirm=yes; else echo confirm=no; fi ;;
    typeahead) # a key typed after y must not dismiss the result screen
      ui_confirm "Sure?" || true
      ui_pause
      IFS= read -rsn1 k; echo "next=$k" ;;
    pickpick) # Enter typed after a digit pick must not pick in the next list
      ui_pick A apple banana cherry || true
      if ui_pick B apple banana cherry; then echo "second=$UI_CHOICE:$UI_VALUE"; fi ;;
    pickconfirm) # y typed right after a digit pick must answer the confirm that follows
      ui_pick A apple banana cherry || true
      if ui_confirm "Sure?"; then echo confirm=yes; else echo confirm=no; fi ;;
    wide) # a title wider than the terminal is cut, so the in-place redraw stays aligned
      ui_pick "$(printf 'x%.0s' {1..100})TAILMARK" "$(printf 'y%.0s' {1..100})ITEMMARK" short
      echo "picked=$UI_CHOICE" ;;
    twelve) # digits only pick 1-9, so only those items show a number
      mapfile -t items < <(seq -f 'item%g' 1 12)
      ui_pick Twelve "${items[@]}" || true ;;
    long) # 40 items in a 24-row terminal: the list must scroll, not overflow
      mapfile -t items < <(seq -f 'item%g' 1 40)
      if ui_pick Long "${items[@]}"; then echo "picked=$UI_CHOICE:$UI_VALUE"; fi ;;
  esac
  exit 0
fi

fail=0
# expect <case> <wanted text> <key...>
expect() {
  local c="$1" want="$2" out keys
  shift 2
  keys="$(mktemp)"
  printf '%s\n' "$@" >"$keys"
  out="$(python3 "$here/menu-test.py" "$keys" -- bash "$here/ui-selftest.sh" "$c" | tr -d '\r')" || true
  rm -f "$keys"
  if [[ "$out" == *"$want"* ]]; then
    echo "ok   $c: $want"
  else
    echo "FAIL $c: wanted '$want'"; printf '%s\n' "$out" | tail -n 5 | cat -v; fail=1
  fi
}

expect pick 'picked=0:apple' DOWN DOWN DOWN ENTER   # wraps around
expect pick 'picked=1:banana' j ENTER               # j = down
expect pick 'picked=2:cherry' UP ENTER              # up from the top wraps to the end
expect pick 'picked=2:cherry' 3                     # digit picks directly
expect pick 'pick-cancelled' ESC
expect pick 'pick-cancelled' q
expect input 'input=bob' CTRL_U bob ENTER
expect input 'input=def' ENTER                      # Enter keeps the default
expect input 'input-cancelled' CTRL_U ENTER         # empty → cancelled
expect confirm 'confirm=yes' y
expect confirm 'confirm=no' ENTER                   # default No
expect typeahead 'next=z' y+ENTER x z
expect pickpick 'second=1:banana' 3+ENTER 2
expect pickconfirm 'confirm=yes' 3+y
expect wide 'picked=1' DOWN DOWN DOWN ENTER
out="$(printf 'ENTER\n' >"${TMPDIR:-/tmp}/k.$$"; python3 "$here/menu-test.py" "${TMPDIR:-/tmp}/k.$$" -- bash "$here/ui-selftest.sh" wide | tr -d '\r' || true)"
rm -f "${TMPDIR:-/tmp}/k.$$"
if [[ "$out" == *TAILMARK* || "$out" == *ITEMMARK* ]]; then echo "FAIL wide: not cut to the terminal width"; fail=1; else echo "ok   wide: cut to width"; fi
out="$(printf 'ENTER\n' >"${TMPDIR:-/tmp}/k.$$"; python3 "$here/menu-test.py" "${TMPDIR:-/tmp}/k.$$" -- bash "$here/ui-selftest.sh" twelve | tr -d '\r' || true)"
rm -f "${TMPDIR:-/tmp}/k.$$"
if [[ "$out" == *" 9) item9"* && "$out" != *"10) item10"* && "$out" == *item10* ]]; then echo "ok   twelve: numbers only on 1-9"; else echo "FAIL twelve: numbers shown past 9"; fail=1; fi
# A 40-row terminal shows 36 rows of the list: proves the real size is read, not the 24-row fallback
out="$(printf 'ENTER\n' >"${TMPDIR:-/tmp}/k.$$"; MENU_TEST_ROWS=40 python3 "$here/menu-test.py" "${TMPDIR:-/tmp}/k.$$" -- bash "$here/ui-selftest.sh" long | tr -d '\r' || true)"
rm -f "${TMPDIR:-/tmp}/k.$$"
if [[ "$out" == *"item36"* && "$out" != *"item37"* ]]; then echo "ok   long: window follows the terminal height"; else echo "FAIL long: window ignores the terminal height"; fail=1; fi
expect long 'picked=29:item30' UP UP UP UP UP UP UP UP UP UP UP ENTER
# The 24-row window must not print all 40 items at once
out="$(printf 'ENTER\n' >"${TMPDIR:-/tmp}/k.$$"; python3 "$here/menu-test.py" "${TMPDIR:-/tmp}/k.$$" -- bash "$here/ui-selftest.sh" long | tr -d '\r' || true)"
rm -f "${TMPDIR:-/tmp}/k.$$"
if [[ "$out" == *item40* || "$out" != *picked=0:item1* ]]; then
  echo "FAIL long: list overflowed or wrong pick"; fail=1
else
  echo "ok   long: windowed"
fi
exit "$fail"
