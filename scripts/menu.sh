#!/usr/bin/env bash
# Interactive menu: pick what to do with the arrow keys (bare csk opens it). Needs a terminal.
# Usage: csk            (or: csk menu, ./scripts/menu.sh)
# The menu only gathers arguments and asks for confirmation; every action runs one of the other
# scripts, so validation, rollback and messages are exactly those of the commands.
# shellcheck source=scripts/_lib.sh
source "$(dirname "$0")/_lib.sh"
# shellcheck source=scripts/_ui.sh
source "$ROOT/scripts/_ui.sh"

[[ -t 0 && -t 1 ]] || die "The menu needs a terminal — without one, use the commands (csk help)"
need_env
ui_init

caddy_running() { [[ "$(docker inspect -f '{{.State.Running}}' caddy 2>/dev/null)" == true ]]; }
cls() { printf '\e[H\e[2J' >&2; }

header() {
  local state='\e[31mstopped\e[0m'
  caddy_running && state='\e[32mrunning\e[0m'
  cls
  printf '\e[1mcaddy-sitekit\e[0m %s · %s · Caddy: %b\n\n' \
    "$(cat VERSION 2>/dev/null || echo dev)" "$(get_env DOMAIN)" "$state" >&2
}

# run <script> [args...] → run scripts/<script>.sh, keep its output on screen, wait for a key
run() {
  local s="$1" rc=0
  shift
  cls
  printf '\e[1m$ %s\e[0m\n\n' "$(cmd_name "$s")${*:+ $*}" >&2
  "$ROOT/scripts/$s.sh" "$@" || rc=$?
  ((rc == 0)) || printf '\n\e[31m%s failed (exit %d)\e[0m\n' "$(cmd_name "$s")" "$rc" >&2
  ui_pause
}

# confirm_run <question> <script> [args...] → ask first (actions with downtime or side effects)
confirm_run() {
  local q="$1"
  shift
  ui_confirm "$q" && run "$@"
  return 0
}

act_logs() {
  cls
  printf '\e[1mCaddy logs\e[0m \e[2m(Ctrl+C to go back)\e[0m\n\n' >&2
  # A handler (not "ignore") so the menu survives Ctrl+C while the child gets the default action
  trap ':' INT
  "$ROOT/scripts/logs.sh" || true
  trap 'ui_restore; echo >&2; exit 130' INT
}

todo() { cls; echo "Not available yet" >&2; ui_pause; }

main() {
  local items
  while true; do
    header
    items=("Add site" "Remove site" "Networks" "Status" "Logs" "Reload" "Restart" "Start" "Stop"
      "Update (sync)" "Change domain" "Backup" "Restore" "Quit")
    # Caddy stopped → Start first, everything else keeps its order
    caddy_running || items=("Start" "Add site" "Remove site" "Networks" "Status" "Logs" "Reload"
      "Restart" "Stop" "Update (sync)" "Change domain" "Backup" "Restore" "Quit")
    ui_pick "What do you want to do?" "${items[@]}" || break
    case "$UI_VALUE" in
      "Add site") todo ;;
      "Remove site") todo ;;
      Networks) todo ;;
      Status) run status ;;
      Logs) act_logs ;;
      Reload) run reload ;;
      Restart) confirm_run "Restart Caddy? Sites are down for a few seconds." restart ;;
      Start) run start ;;
      Stop) confirm_run "Stop Caddy? Every site goes offline." stop ;;
      "Update (sync)") todo ;;
      "Change domain") todo ;;
      Backup) run backup ;;
      Restore) todo ;;
      Quit) break ;;
    esac
  done
  cls
}

main
