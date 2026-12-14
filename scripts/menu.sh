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

# run <script> [args...] → run scripts/<script>.sh, keep its output on screen, wait for a key.
# Always returns 0 (the menu goes on); the script's exit code is left in RUN_RC.
RUN_RC=0
run() {
  local s="$1" rc=0
  shift
  cls
  printf '\e[1m$ %s\e[0m\n\n' "$(cmd_name "$s")${*:+ $*}" >&2
  "$ROOT/scripts/$s.sh" "$@" || rc=$?
  ((rc == 0)) || printf '\n\e[31m%s failed (exit %d)\e[0m\n' "$(cmd_name "$s")" "$rc" >&2
  RUN_RC=$rc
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
  # A handler (not "ignore") so the menu survives Ctrl+C while the child gets the default action.
  # Set before the "Ctrl+C to go back" line appears, so no Ctrl+C can arrive in between.
  local rc=0
  trap ':' INT
  cls
  printf '\e[1mCaddy logs\e[0m \e[2m(Ctrl+C to go back)\e[0m\n\n' >&2
  "$ROOT/scripts/logs.sh" || rc=$?
  trap 'ui_restore; echo >&2; exit 130' INT
  # 130 = Ctrl+C (the normal way out); anything else is an error worth reading
  if ((rc != 0 && rc != 130)); then ui_pause; fi
}

# running_containers → names of running containers except caddy, sorted
running_containers() { docker ps --format '{{.Names}}' | grep -vx caddy | LC_ALL=C sort || true; }
# exposed_ports <container> → its exposed TCP ports, one per line, sorted
exposed_ports() {
  docker inspect -f '{{range $p, $_ := .Config.ExposedPorts}}{{$p}} {{end}}' "$1" 2>/dev/null \
    | tr ' ' '\n' | sed -n 's#/tcp$##p' | sort -n || true
}

act_add_site() {
  local c port net="" name host n shared="" cnets caddy_nets cs=() ps=() nets=() args
  mapfile -t cs < <(running_containers)
  ui_pick "Which app (container)?" "${cs[@]}" "Type a container name…" || return 0
  if ((UI_CHOICE == ${#cs[@]})); then ui_input "Container name" || return 0; fi
  c="$UI_VALUE"

  mapfile -t ps < <(exposed_ports "$c")
  if ((${#ps[@]} >= 2)); then
    ui_pick "Which port of $c?" "${ps[@]}" || return 0
  else
    ui_input "Port of $c" "${ps[0]:-}" || return 0
  fi
  port="$UI_VALUE"

  # Caddy must share a network with the app: offer to join one of the app's networks
  cnets="$(container_networks "$c")"
  caddy_nets="$(container_networks caddy)"
  # No caddy container yet → the networks it will join when started
  [[ -n "$caddy_nets" ]] || caddy_nets="proxy $(extra_networks | tr '\n' ' ')"
  for n in $cnets; do if [[ " $caddy_nets" == *" $n "* ]]; then shared=1; fi; done
  if [[ -n "$cnets" && -z "$shared" ]]; then
    # Docker's built-in networks can't be shared with Caddy (see network.sh): don't offer them
    for n in $cnets; do
      if [[ "$n" != bridge && "$n" != host && "$n" != none ]]; then nets+=("$n"); fi
    done
  fi
  if ((${#nets[@]} > 0)); then
    ui_pick "Caddy can't reach $c. Join one of its networks?" "${nets[@]}" "Skip" || return 0
    if ((UI_CHOICE < ${#nets[@]})); then
      net="$UI_VALUE"
      if [[ "$net" == *_default ]] && ! ui_confirm "$net is deleted by the app's 'docker compose down' (then Caddy can't start until it exists again). Join anyway?"; then
        return 0
      fi
    fi
  fi

  ui_input "Subdomain (or full domain)" "$c" || return 0
  name="${UI_VALUE,,}"
  host="$name"
  [[ "$name" == *.* ]] || host="$name.$(get_env DOMAIN)"
  args=("$name" "$c:$port")
  [[ -z "$net" ]] || args+=(--network "$net")
  printf '\n  https://%s → %s:%s%s\n\n' "$host" "$c" "$port" "${net:+  (Caddy joins $net)}" >&2
  confirm_run "Add this site?" add-site "${args[@]}"
}

act_remove_site() {
  local f ss=()
  for f in caddy/sites/*.caddy; do
    if [[ -e "$f" ]]; then ss+=("$(basename "$f" .caddy)"); fi
  done
  if ((${#ss[@]} == 0)); then cls; echo "No sites yet" >&2; ui_pause; return 0; fi
  ui_pick "Remove which site?" "${ss[@]}" || return 0
  confirm_run "Remove $UI_VALUE?" remove-site "$UI_VALUE"
}

act_networks() {
  local nets=()
  ui_pick "Networks" "List" "Add (Caddy joins it)" "Remove (Caddy leaves it)" || return 0
  case "$UI_CHOICE" in
    0) run network list ;;
    1) ui_input "Network name" && confirm_run "Caddy joins $UI_VALUE (created if missing)?" network add "$UI_VALUE" ;;
    2)
      mapfile -t nets < <("$ROOT/scripts/network.sh" names)
      if ((${#nets[@]} == 0)); then cls; echo "No extra networks — Caddy only joins proxy" >&2; ui_pause; return 0; fi
      ui_pick "Caddy leaves which network?" "${nets[@]}" || return 0
      confirm_run "Caddy leaves $UI_VALUE?" network remove "$UI_VALUE"
      ;;
  esac
  return 0
}

act_sync() {
  local args=()
  ui_pick "Update to" "Latest release" "A specific tag or file…" || return 0
  if ((UI_CHOICE == 1)); then
    ui_input "Tag (e.g. v1.2.0) or path to a .tar.gz" || return 0
    args=("$UI_VALUE")
  fi
  RUN_RC=1
  confirm_run "Update caddy-sitekit to ${args[0]:-the latest release}?" sync "${args[@]}"
  # sync replaced this script (and _ui.sh) on disk: continue in the new version
  if ((RUN_RC == 0)); then exec "$ROOT/scripts/menu.sh"; fi
}

act_domain() {
  local d e
  ui_input "Domain" "$(get_env DOMAIN)" || return 0
  d="${UI_VALUE,,}"
  ui_input "Let's Encrypt email" "$(get_env ACME_EMAIL)" || return 0
  e="$UI_VALUE"
  confirm_run "Switch to $d ($e)? Caddy restarts." update-domain "$d" "$e"
}

act_restore() {
  local fs=()
  mapfile -t fs < <(ls -1t cert-backups/*.tar.gz 2>/dev/null || true)
  if ((${#fs[@]} == 0)); then cls; echo "No backups in cert-backups/ — use Backup first" >&2; ui_pause; return 0; fi
  ui_pick "Restore which backup? (newest first)" "${fs[@]}" || return 0
  confirm_run "Restore $UI_VALUE? Caddy restarts." restore "$UI_VALUE"
}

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
      "Add site") act_add_site ;;
      "Remove site") act_remove_site ;;
      Networks) act_networks ;;
      Status) run status ;;
      Logs) act_logs ;;
      Reload) run reload ;;
      Restart) confirm_run "Restart Caddy? Sites are down for a few seconds." restart ;;
      Start) run start ;;
      Stop) confirm_run "Stop Caddy? Every site goes offline." stop ;;
      "Update (sync)") act_sync ;;
      "Change domain") act_domain ;;
      Backup) run backup ;;
      Restore) act_restore ;;
      Quit) break ;;
    esac
  done
  cls
}

# Call main on the same line as exit: sync can overwrite this file while it runs
main "$@"; exit
