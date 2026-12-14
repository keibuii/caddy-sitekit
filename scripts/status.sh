#!/usr/bin/env bash
# Show the version, container status, networks and list of sites
# shellcheck source=scripts/_lib.sh
source "$(dirname "$0")/_lib.sh"
need_env
domain="$(get_env DOMAIN)"

echo "Version: $(cat VERSION 2>/dev/null || echo 'dev (running from the repo)')"
echo "Domain:  $domain"
echo
docker compose ps
echo
echo "Networks:"
"$ROOT/scripts/network.sh" list | sed 's/^/  /'
echo
echo "Sites:"
for f in caddy/sites/*.caddy; do
  [[ -e "$f" ]] || continue
  host="$(grep -m1 '{[[:space:]]*$' "$f" | sed 's/[[:space:]]*{[[:space:]]*$//' || true)"
  [[ -n "$host" ]] || host="$(head -n1 "$f" | cut -d' ' -f1)"
  printf '  https://%-40s (%s)\n' "${host//\{\$DOMAIN\}/$domain}" "$(basename "$f")"
done
