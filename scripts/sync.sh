#!/usr/bin/env bash
# Update the package to a new release and apply it (zero downtime unless compose changes).
# Usage: ./scripts/sync.sh                      # latest release
#        ./scripts/sync.sh v1.2.0               # a specific tag (also used for rollback)
#        ./scripts/sync.sh ./caddy-sitekit-v1.2.0.tar.gz   # a local file, no token needed
#
# Checksum: downloads from GitHub are always verified against the release's .sha256 (missing → stop).
# For a local file, it is verified if <file>.sha256 sits next to it; otherwise warn and skip.
# Provenance: when gh is installed and logged in (or GH_TOKEN is set), downloads must carry GitHub's
# build attestation from this repo's release workflow for that tag (stop otherwise; for releases
# older than this check: CSK_NO_PROVENANCE=1). For a local file it is only reported.
#
# Downloading from GitHub: public repos need no setup. Optional .sync.env file (chmod 600)
# next to docker-compose.yml:
#   GH_TOKEN=github_pat_...   # ONLY for private repos: fine-grained PAT, this repo only,
#                             # Contents: Read-only
#   GH_REPO=owner/caddy-sitekit   # defaults to the REPO file in the package
#
# Kept: .env, .sync.env, docker-compose.override.yml (extra networks, see network.sh) and every
# server-only file under caddy/ (sites, local/, your snippets).
# Removed: files present in the old version but dropped by the new one. The old version is backed up to .backup/.

# Make a file path absolute before _lib.sh cds into the root folder
target="${1:-latest}"
[[ -f "$target" ]] && target="$(cd "$(dirname "$target")" && pwd)/$(basename "$target")"

# shellcheck source=scripts/_lib.sh
source "$(dirname "$0")/_lib.sh"

# verify_checksum <file> <.sha256 file> — stop if the hash doesn't match
verify_checksum() {
  local want got
  want="$(awk 'NR == 1 { print $1 }' "$2")"
  if command -v sha256sum >/dev/null; then
    got="$(sha256sum "$1" | awk '{ print $1 }')"
  else
    got="$(shasum -a 256 "$1" | awk '{ print $1 }')"
  fi
  [[ -n "$want" && "$want" == "$got" ]] \
    || die "Checksum mismatch — the file is corrupt or not the released build (expected ${want:-?}, got $got)"
  log "Checksum OK"
}

download() { # download <tag|latest> <tarball dest> <.sha256 dest>
  if [[ -f .sync.env ]]; then
    set -a
    # shellcheck disable=SC1091
    source .sync.env
    set +a
  fi
  local repo="${GH_REPO:-$(cat REPO 2>/dev/null || true)}"
  [[ -n "$repo" ]] || die "Missing GH_REPO in .sync.env"
  # Parse JSON with python3: preinstalled on Rocky (dnf runs on Python), so no jq needed
  local py
  py="$(command -v python3 || true)"
  [[ -z "$py" && -x /usr/libexec/platform-python ]] && py=/usr/libexec/platform-python
  [[ -n "$py" ]] || die "python3 is required: sudo dnf -y install python3"

  local api="https://api.github.com/repos/$repo/releases" json info tag name asset sum hint
  local auth=() # public repo: unauthenticated calls (limit 60 requests/hour/IP, sync uses 3)
  if [[ -n "${GH_TOKEN:-}" ]]; then
    # Keep the token header in a file so it doesn't show up in `ps`
    (umask 077; printf 'Authorization: Bearer %s\n' "$GH_TOKEN" >"$tmp/auth.hdr")
    auth=(-H @"$tmp/auth.hdr")
    hint="wrong tag, expired token or missing permission?"
  else
    hint="wrong tag? private repos need GH_TOKEN in .sync.env"
  fi
  if [[ "$1" == latest ]]; then api="$api/latest"; else api="$api/tags/$1"; fi

  json="$(curl -fsSL "${auth[@]}" -H 'Accept: application/vnd.github+json' "$api")" \
    || die "Cannot fetch release '$1' of $repo ($hint)"
  # JSON → 4 lines: tag, tarball name, tarball URL, .sha256 URL (empty line if missing)
  info="$("$py" -I -c '
import json, re, sys
r = json.load(sys.stdin)
assets = {a["name"]: a["url"] for a in r.get("assets", [])}
name = next((n for n in assets if re.fullmatch(r"caddy-sitekit-.*\.tar\.gz", n)), "")
print(r.get("tag_name", ""), name, assets.get(name, ""), assets.get(name + ".sha256", ""), sep="\n")
' <<<"$json")" || die "Cannot parse release data from GitHub"
  local f
  mapfile -t f <<<"$info" # $(...) strips trailing empty lines → mapfile instead of read (read fails at EOF)
  tag="${f[0]:-}" name="${f[1]:-}" asset="${f[2]:-}" sum="${f[3]:-}"
  [[ -n "$name" ]] || die "Release $tag has no caddy-sitekit-*.tar.gz file"
  [[ -n "$sum" ]] || die "Release is missing $name.sha256 — cannot verify, stopping"

  log "Downloading $tag from $repo"
  curl -fsSL "${auth[@]}" -H 'Accept: application/octet-stream' -o "$2" "$asset"
  curl -fsSL "${auth[@]}" -H 'Accept: application/octet-stream' -o "$3" "$sum"

  # The .sha256 sits next to the tarball, so whoever can replace one can replace both. GitHub's
  # build attestation proves the tarball came from this repo's release workflow for this tag.
  local prc=0
  verify_provenance "$2" "$repo" "$tag" || prc=$?
  case "$prc" in
    0) log "Provenance OK: built by $repo's release workflow from $tag" ;;
    2) log "Note: build provenance not checked — install gh and log in (or set GH_TOKEN) to check it" ;;
    *)
      if [[ "${CSK_NO_PROVENANCE:-}" == 1 ]]; then
        log "Warning: $name has no valid build provenance — installing anyway (CSK_NO_PROVENANCE=1)"
      else
        die "$name has no valid build provenance: not built by $repo's release workflow from $tag (tampered release?). Releases made before provenance support: CSK_NO_PROVENANCE=1 $(cmd_name sync) $tag"
      fi
      ;;
  esac
}

main() {
  need_env
  # .sync.env may hold a GitHub token, and it is sourced as shell: only you may read or write it
  if [[ -f .sync.env && -n "$(find .sync.env \( -perm -g=r -o -perm -o=r -o -perm -g=w -o -perm -o=w \) -print)" ]]; then
    die "Other users can read or change .sync.env (it may hold a token) — run: chmod 600 .sync.env"
  fi
  # Staging dir lives inside ROOT so docker can mount it (Colima/remote hosts can't see /tmp)
  tmp="$(mktemp -d "$ROOT/.sync.XXXXXX")"
  trap 'rm -rf "$tmp"' EXIT

  if [[ -f "$target" ]]; then
    cp "$target" "$tmp/pkg.tar.gz"
    if [[ -f "$target.sha256" ]]; then
      verify_checksum "$tmp/pkg.tar.gz" "$target.sha256"
    else
      log "Warning: no $(basename "$target").sha256 next to the file — skipping checksum verification"
    fi
    # A local file may be your own build: provenance is reported, not required
    local repo prc=0
    repo="$(cat REPO 2>/dev/null || true)"
    if [[ -n "$repo" ]]; then
      verify_provenance "$tmp/pkg.tar.gz" "$repo" || prc=$?
      case "$prc" in
        0) log "Provenance OK: built by $repo's release workflow" ;;
        1) log "Warning: no build provenance from $repo's release workflow (fine for your own build)" ;;
      esac
    fi
  else
    download "$target" "$tmp/pkg.tar.gz" "$tmp/pkg.sha256"
    verify_checksum "$tmp/pkg.tar.gz" "$tmp/pkg.sha256"
  fi

  tar -xzf "$tmp/pkg.tar.gz" -C "$tmp"
  local new="$tmp/caddy-sitekit" f
  [[ -f "$new/.MANIFEST" && -f "$new/docker-compose.yml" ]] || die "Invalid package"

  local old_ver new_ver
  old_ver="$(cat VERSION 2>/dev/null || echo '?')"
  new_ver="$(cat "$new/VERSION")"

  # Server-only files = anything under caddy/ (sites, local/, your own snippets) that is not
  # part of the old version. Copy them into the new version so they are validated together.
  while IFS= read -r f; do
    if [[ -f .MANIFEST ]] && grep -qxF "$f" .MANIFEST; then continue; fi
    [[ -e "$new/$f" ]] && continue
    log "Keeping server file: $f"
    mkdir -p "$new/$(dirname "$f")"
    cp -p "$f" "$new/$f"
  done < <(find caddy -type f | LC_ALL=C sort)

  log "Validating config $new_ver"
  validate_config "$new" || die "New config is invalid — keeping $old_ver"

  # Back up the current version, keep the 5 most recent
  local bak
  bak=".backup/$(date +%Y%m%d-%H%M%S)-$old_ver"
  # Private: the copy includes caddy/local (e.g. basic-auth hashes)
  (
    umask 077
    mkdir -p "$bak"
    chmod 700 .backup
    cp -R caddy scripts docker-compose.yml "$bak"/
    for f in VERSION REPO .MANIFEST .env.example README.md docker-compose.override.yml; do
      if [[ -e "$f" ]]; then cp "$f" "$bak"/; fi
    done
  )
  # shellcheck disable=SC2012 # folder names are generated by this script, no odd characters
  ls -1d .backup/*/ | sort -r | tail -n +6 | while IFS= read -r f; do rm -rf -- "$f"; done

  # Remove files the new version dropped
  if [[ -f .MANIFEST ]]; then
    while IFS= read -r f; do
      [[ -n "$f" && -e "$f" ]] || continue
      log "Removing $f"
      rm -f -- "$f"
    done < <(comm -23 <(sort .MANIFEST) <(sort "$new/.MANIFEST"))
  fi

  cp -R "$new"/. "$ROOT"/

  ensure_network
  docker compose up -d # only recreates the container if docker-compose.yml changed
  "$ROOT/scripts/reload.sh"
  log "Synced: $old_ver -> $new_ver (backup: $bak)"
}

# Call main on the same line as exit: bash has read the whole script before cp overwrites it
main "$@"; exit
