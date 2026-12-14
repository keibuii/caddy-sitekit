#!/usr/bin/env bash
# Manage the extra Docker networks Caddy joins (e.g. one per app, so apps can't reach each other).
# Usage: ./scripts/network.sh list
#        ./scripts/network.sh add <network>               # create it if missing, Caddy joins now (no restart)
#        ./scripts/network.sh remove <network> [--force]  # Caddy leaves it; refuses while a site still needs it
# Caddy always joins "proxy" (docker-compose.yml). Extra networks are stored in
# docker-compose.override.yml (server-only, written by this script, kept by sync.sh), so Caddy
# rejoins them whenever it is recreated. Networks themselves are never deleted (apps use them too).
# shellcheck source=scripts/_lib.sh
source "$(dirname "$0")/_lib.sh"

usage() { die "Usage: $ME list | add <network> | remove <network> [--force]"; }

caddy_running() { [[ "$(docker inspect -f '{{.State.Running}}' caddy 2>/dev/null)" == true ]]; }
caddy_on() { [[ " $(container_networks caddy)" == *" $1 "* ]]; }
# has <item> [list...] → exit 0 if item is in the list
has() { local x n="$1"; shift; for x in "$@"; do [[ "$x" == "$n" ]] && return 0; done; return 1; }

# Save / restore the override file, to roll back when docker fails
bak=""
save_override() {
  bak="$(mktemp)"
  if [[ -f "$OVERRIDE" ]]; then cp -p "$OVERRIDE" "$bak"; else rm -f "$bak"; fi
}
restore_override() {
  if [[ -e "$bak" ]]; then mv "$bak" "$OVERRIDE"; else rm -f "$OVERRIDE"; fi
}

cmd_list() {
  local n state others
  printf '%-24s %-12s %s\n' NETWORK CADDY 'OTHER CONTAINERS'
  while IFS= read -r n; do
    if ! docker network inspect "$n" >/dev/null 2>&1; then state=missing
    elif caddy_on "$n"; then state=joined
    elif caddy_running; then state='not joined'
    else state='(stopped)'
    fi
    others="$(docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' "$n" 2>/dev/null \
      | tr ' ' '\n' | grep -vx -e caddy -e '' | paste -sd ' ' - || true)"
    printf '%-24s %-12s %s\n' "$n" "$state" "${others:--}"
  done < <(echo proxy; extra_networks)
}

cmd_add() {
  local n="$1" nets
  valid_network "$n" || die "Invalid network name: $n"
  if [[ "$n" == proxy ]]; then log "Caddy always joins proxy"; return; fi
  # Docker's built-in networks: compose can't attach Caddy to them (bridge has no DNS either)
  [[ "$n" != bridge && "$n" != host && "$n" != none ]] \
    || die "$n is a Docker built-in network — put the app on a network of its own (docker network create <name>)"
  mapfile -t nets < <(extra_networks)

  save_override
  if has "$n" "${nets[@]}"; then
    log "Network $n is already in the list"
  else
    write_override "${nets[@]}" "$n"
    log "Added $n to $OVERRIDE"
  fi
  if ! docker network inspect "$n" >/dev/null 2>&1; then
    log "Creating network $n"
    docker network create "$n" >/dev/null || { restore_override; die "Cannot create network $n"; }
  fi
  if caddy_running && ! caddy_on "$n"; then
    docker network connect "$n" caddy || { restore_override; die "Caddy could not join $n — reverted"; }
    log "Caddy joined $n"
  fi
  rm -f "$bak"
}

cmd_remove() {
  local n="$1" force="${2:-}" nets keep f c cn k blockers=()
  [[ "$force" == "" || "$force" == --force ]] || usage
  [[ "$n" != proxy ]] || die "proxy is the default network and cannot be removed"
  mapfile -t nets < <(extra_networks)
  has "$n" "${nets[@]}" || die "Not an extra network: $n (see: $(cmd_name network) list)"
  keep=(proxy)
  for k in "${nets[@]}"; do [[ "$k" == "$n" ]] || keep+=("$k"); done

  # A site still needs this network when its upstream container is on it and on no other Caddy network
  if [[ -z "$force" ]]; then
    for f in caddy/sites/*.caddy; do
      [[ -e "$f" ]] || continue
      while IFS= read -r c; do
        cn=" $(container_networks "$c")"
        [[ "$cn" == *" $n "* ]] || continue
        for k in "${keep[@]}"; do [[ "$cn" == *" $k "* ]] && continue 2; done
        blockers+=("$(basename "$f" .caddy) → $c")
      done < <(awk '$1 == "reverse_proxy" { for (i = 2; i <= NF; i++) { sub(/^[a-z]+:\/\//, "", $i); split($i, a, ":"); print a[1] } }' "$f" | sort -u)
    done
    if ((${#blockers[@]})); then
      printf '!! Sites still reach their app through %s:\n' "$n" >&2
      printf '!!   %s\n' "${blockers[@]}" >&2
      die "Remove those sites first, or use --force"
    fi
  fi

  save_override
  write_override "${keep[@]:1}"
  if caddy_running && caddy_on "$n"; then
    docker network disconnect "$n" caddy || { restore_override; die "Caddy could not leave $n — reverted"; }
  fi
  rm -f "$bak"
  log "Caddy left $n (the network itself is kept; delete it with: docker network rm $n)"
}

case "${1:-}" in
  list | ls) [[ $# -eq 1 ]] || usage; cmd_list ;;
  add) [[ $# -eq 2 ]] || usage; cmd_add "$2" ;;
  remove | rm) [[ $# -eq 2 || $# -eq 3 ]] || usage; cmd_remove "$2" "${3:-}" ;;
  names) extra_networks ;; # used by tab-completion
  *) usage ;;
esac
