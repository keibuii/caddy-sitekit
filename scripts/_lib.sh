# shellcheck shell=bash
# Shared helpers for all scripts — sourced, not executed directly.
# Every script runs from the root folder (repo or package), wherever it is called from.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# cmd_name <command> → how the user calls a command, for messages: "csk <command>" when
# started through csk (it exports CSK_VIA=1), otherwise "./scripts/<command>.sh"
cmd_name() { if [[ -n "${CSK_VIA:-}" ]]; then echo "csk $1"; else echo "./scripts/$1.sh"; fi; }
# shellcheck disable=SC2034 # used by the scripts that source this file
ME="$(cmd_name "$(basename "$0" .sh)")" # this script, as the user called it (for usage lines)

log() { printf '>> %s\n' "$*"; }
die() { printf '!! %s\n' "$*" >&2; exit 1; }

need_env() {
  [[ -f .env ]] || die "Missing .env — run: $(cmd_name init) <domain> <email>"
}

# get_env KEY → print the value of KEY in .env (empty if missing)
get_env() {
  sed -n "s/^$1=//p" .env | tail -n1
}

# set_env KEY VALUE → update (or append) the KEY=VALUE line in .env
set_env() {
  local tmp
  tmp="$(mktemp)"
  # Pass key/value via the environment: awk -v would interpret backslash escapes
  K="$1" V="$2" awk '
    BEGIN { k = ENVIRON["K"]; v = ENVIRON["V"] }
    index($0, k "=") == 1 { print k "=" v; done = 1; next }
    { print }
    END { if (!done) print k "=" v }
  ' .env >"$tmp"
  cat "$tmp" >.env # overwrite contents, keep .env permissions/owner
  rm -f "$tmp"
}

# valid_domain / valid_email <value> → exit 0 if valid (domain must be lowercase)
valid_domain() { [[ "$1" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]]; }
valid_email() { [[ "$1" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ && "$1" != *[\\\"\']* ]]; }

need_running() {
  [[ "$(docker inspect -f '{{.State.Running}}' caddy 2>/dev/null)" == true ]] \
    || die "Caddy is not running — run $(cmd_name start) first"
}

# Extra networks: Caddy always joins "proxy" (docker-compose.yml). Networks added with
# network.sh are listed in docker-compose.override.yml, which docker compose merges in by
# itself. That file is server-only, written only by network.sh (it refuses a hand-written
# one), never packaged, and kept by sync.sh.
OVERRIDE=docker-compose.override.yml
OVERRIDE_MARK='# Managed by csk network'

# valid_network <name> → exit 0 if usable as a Docker network name
valid_network() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ && ${#1} -le 64 ]]; }

# extra_networks → the extra networks Caddy joins, one per line
extra_networks() {
  [[ -f "$OVERRIDE" ]] || return 0
  sed -n 's/^  \([A-Za-z0-9][A-Za-z0-9_.-]*\): { external: true }$/\1/p' "$OVERRIDE"
}

# write_override [network...] → rewrite docker-compose.override.yml (deleted when empty)
write_override() {
  if [[ -f "$OVERRIDE" && "$(head -n1 "$OVERRIDE")" != "$OVERRIDE_MARK"* ]]; then
    die "$OVERRIDE was not written by $(cmd_name network) — merge your changes into it by hand or move it away"
  fi
  if [[ $# -eq 0 ]]; then rm -f "$OVERRIDE"; return; fi
  local n
  {
    echo "$OVERRIDE_MARK (scripts/network.sh): don't edit by hand. Server-only, kept by sync."
    echo '# Extra Docker networks Caddy joins, on top of "proxy" from docker-compose.yml.'
    echo 'services:'
    echo '  caddy:'
    echo '    networks:'
    for n in "$@"; do echo "      $n: {}"; done
    echo 'networks:'
    for n in "$@"; do echo "  $n: { external: true }"; done
  } >"$OVERRIDE"
}

# container_networks <container> → its networks, space-separated with a trailing space (empty if missing)
container_networks() {
  docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$1" 2>/dev/null || true
}

# ensure_network → create "proxy" and every extra network that is missing (compose needs them)
ensure_network() {
  local n
  while IFS= read -r n; do
    docker network inspect "$n" >/dev/null 2>&1 || {
      log "Creating network $n"
      docker network create "$n" >/dev/null
    }
  done < <(echo proxy; extra_networks)
}

# verify_provenance <file> <owner/repo> [tag] [workflow] → check GitHub's build attestation: the
# file was built by <repo>'s release workflow on a GitHub-hosted runner (from refs/tags/<tag> when
# a tag is given). Unlike the .sha256 next to it, this can't be forged by someone who can only
# replace release files. Returns 0 = verified, 1 = not verified (tampered, no attestation, other
# workflow or tag), 2 = can't check here (gh missing or not logged in: no GH_TOKEN either).
verify_provenance() {
  command -v gh >/dev/null 2>&1 || return 2
  [[ -n "${GH_TOKEN:-}" ]] || gh auth status >/dev/null 2>&1 || return 2
  local args=(attestation verify "$1" --repo "$2" --deny-self-hosted-runners
    --signer-workflow "$2/${4:-.github/workflows/release.yml}")
  [[ -z "${3:-}" ]] || args+=(--source-ref "refs/tags/$3")
  gh "${args[@]}" >/dev/null 2>&1 || return 1
}

# caddy_image [root dir] → the Caddy image declared in docker-compose.yml
caddy_image() {
  local img
  img="$(sed -n 's/^[[:space:]]*image:[[:space:]]*\([^[:space:]#]*\).*/\1/p' "${1:-.}/docker-compose.yml" | head -n1)"
  [[ -n "$img" ]] || die "Cannot read the image from ${1:-.}/docker-compose.yml"
  echo "$img"
}

# validate_config <package root dir> → validate caddy/ in a throwaway container,
# using the exact image that package declares
validate_config() {
  local out img
  img="$(caddy_image "$1")"
  out="$(docker run --rm --env-file .env -v "$1/caddy:/etc/caddy:ro,z" "$img" \
    caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile 2>&1)" || {
    printf '%s\n' "$out" >&2
    return 1
  }
}
