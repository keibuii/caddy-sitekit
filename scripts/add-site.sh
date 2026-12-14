#!/usr/bin/env bash
# Add a site in one command: create the file, validate, reload (zero downtime), probe it.
# Usage: ./scripts/add-site.sh <subdomain|domain> <port|container:port> [--network <name>]
#   ./scripts/add-site.sh blog ghost:2368          # blog.<DOMAIN> → container ghost, port 2368
#   ./scripts/add-site.sh blog 2368                # port only → container with the same name (blog:2368)
#   ./scripts/add-site.sh api.other.com api:8080   # contains a dot → full domain, DOMAIN not appended
#   ./scripts/add-site.sh api api:8080 --network app-a   # Caddy also joins network app-a (see network.sh)
# Invalid config → the new file is removed (and a network added by this call is dropped again).
# Sites live only on the server (caddy/sites/ is not in git); sync.sh always keeps them.
# shellcheck source=scripts/_lib.sh
source "$(dirname "$0")/_lib.sh"
need_env
usage="Usage: $ME <subdomain|domain> <port|container:port> [--network <name>]"
args=() network=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --network) [[ $# -ge 2 ]] || die "$usage"; network="$2"; shift 2 ;;
    --network=*) network="${1#*=}"; shift ;;
    -*) die "$usage" ;;
    *) args+=("$1"); shift ;;
  esac
done
[[ ${#args[@]} -eq 2 ]] || die "$usage"
set -- "${args[@]}"
[[ -z "$network" ]] || valid_network "$network" || die "Invalid network name: $network"

name="${1,,}"; target="$2"
label='[a-z0-9]([a-z0-9-]*[a-z0-9])?'

# Host: with a dot = full domain, without = subdomain of DOMAIN
if [[ "$name" == *.* ]]; then
  [[ "$name" =~ ^($label\.)+$label$ ]] || die "Invalid domain: $name"
  host="$name"; shown="$name"
else
  [[ "$name" =~ ^$label$ ]] || die "Invalid subdomain: $name (only a-z, 0-9 and -)"
  host="${name}.{\$DOMAIN}"; shown="${name}.$(get_env DOMAIN)"
fi

# Upstream: port only → container named after the first label of the name
if [[ "$target" =~ ^[1-9][0-9]*$ ]]; then
  container="${name%%.*}"; port="$target"
elif [[ "$target" =~ ^([A-Za-z0-9][A-Za-z0-9_.-]*):([1-9][0-9]*)$ ]]; then
  container="${BASH_REMATCH[1]}"; port="${BASH_REMATCH[2]}"
else
  die "Invalid upstream: $target (expected <port> or <container>:<port>, port without leading zeros)"
fi
((${#port} <= 5 && port <= 65535)) || die "Invalid port: $port"

file="caddy/sites/${name}.caddy"
[[ -e "$file" ]] && die "Site already exists: $file"
need_running

# --network: Caddy joins that network too (remembered in the override file, no restart)
new_net=""
if [[ -n "$network" && "$network" != proxy ]]; then
  [[ $'\n'"$(extra_networks)"$'\n' == *$'\n'"$network"$'\n'* ]] || new_net=1
  "$ROOT/scripts/network.sh" add "$network"
fi
drop_new_net() {
  if [[ -n "$new_net" ]]; then "$ROOT/scripts/network.sh" remove "$network" --force || true; fi
}

# The container must share a network with Caddy, otherwise Caddy returns 502
nets="$(container_networks "$container")"
caddy_nets="$(container_networks caddy)"
shared=""
for n in $nets; do [[ " $caddy_nets" == *" $n "* ]] && shared=1; done
net_hint="${network:-proxy}"
if [[ -z "$nets" ]]; then
  log "Warning: no container '$container' yet — the site will return 502 until the app runs on network $net_hint"
elif [[ -z "$shared" ]]; then
  log "Warning: container '$container' shares no network with Caddy (it is on: ${nets% }; Caddy: ${caddy_nets% })"
  log "  Put the app on $net_hint — in its compose: networks: [$net_hint]   +   networks: { $net_hint: { external: true } }"
fi

# Ports the app publishes on all interfaces: Docker opens them in iptables itself, past firewalld,
# so only the cloud firewall stands between them and the internet. Caddy doesn't need them.
open_ports=""
for b in $(docker inspect -f '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostIp}}={{.HostPort}} {{end}}{{end}}' "$container" 2>/dev/null || true); do
  case "${b%%=*}" in "" | 0.0.0.0 | ::) [[ " $open_ports " == *" ${b#*=} "* ]] || open_ports+=" ${b#*=}" ;; esac
done
if [[ -n "$open_ports" ]]; then
  log "Warning: container '$container' publishes port(s)$open_ports on all interfaces. Docker opens them past"
  log "  firewalld, so they are reachable from the internet unless your cloud firewall blocks them."
  log "  Caddy doesn't need them: remove 'ports:' from the app's compose (or bind to 127.0.0.1:...)."
fi

mkdir -p caddy/sites
cat >"$file" <<CADDY
${host} {
	import common
	reverse_proxy ${container}:${port}
}
CADDY
log "Created $file: $shown → $container:$port"

if ! "$ROOT/scripts/reload.sh"; then
  rm -f -- "$file"
  drop_new_net
  die "Invalid config — removed $file, Caddy keeps the previous config"
fi

# Probe through the local Caddy (independent of DNS); wait up to ~30s for the certificate
code=000
for _ in $(seq 1 15); do
  code="$(curl -sk -o /dev/null -w '%{http_code}' --max-time 5 \
    --resolve "$shown:443:127.0.0.1" "https://$shown/" || true)"
  [[ "$code" != 000 ]] && break
  sleep 2
done
case "$code" in
  2* | 3* | 401 | 403 | 404) log "OK ($code): https://$shown" ;;
  502) log "Caddy returned 502: check that container '$container' is running, listens on port $port and shares a network with Caddy ($(cmd_name network) list)" ;;
  000) log "No certificate/HTTPS after 30s — does DNS point to this server? See: $(cmd_name logs)" ;;
  *) log "Added, but the app returned $code: https://$shown" ;;
esac
