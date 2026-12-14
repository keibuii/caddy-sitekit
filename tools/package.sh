#!/usr/bin/env bash
# Build the deploy package: dist/caddy-sitekit-<version>.tar.gz (+ .sha256)
# Usage: tools/package.sh [version]     (default: git describe)
# Excludes: scripts listed in EXCLUDE, examples/, tools/, .github/, CLAUDE.md
set -euo pipefail
cd "$(dirname "$0")/.."

EXCLUDE=(setup-oracle.sh) # safeguard: the server setup script lives outside git (local/) and must never ship

version="${1:-$(git describe --tags --always --dirty 2>/dev/null || echo dev)}"
name=caddy-sitekit
stage="dist/$name"
tarball="$name-$version.tar.gz"

rm -rf dist
mkdir -p "$stage/scripts"
cp -R docker-compose.yml .env.example README.md LICENSE caddy "$stage/"
# Sites and local config live only on the server: never package them
# (not even test files left on the build machine)
rm -rf "$stage/caddy/sites" "$stage/caddy/local"
mkdir -p "$stage/caddy/sites"
for f in scripts/*.sh; do
  [[ " ${EXCLUDE[*]} " == *" $(basename "$f") "* ]] && continue
  cp "$f" "$stage/scripts/"
done
chmod 755 "$stage"/scripts/*.sh
chmod 644 "$stage"/scripts/_*.sh # sourced helpers, not commands

echo "$version" >"$stage/VERSION"
# owner/repo so sync.sh knows where to download releases from (set automatically by GitHub Actions)
[[ -n "${GITHUB_REPOSITORY:-}" ]] && echo "$GITHUB_REPOSITORY" >"$stage/REPO"
# File list of this version — sync.sh uses it to detect files dropped by a later version
(cd "$stage" && find . -type f ! -name .MANIFEST | sed 's|^\./||' | LC_ALL=C sort) >"$stage/.MANIFEST"

# Store files as root:root so extracting as root doesn't leave a stray uid (GNU tar vs bsdtar flags)
if grep -q GNU <<<"$(tar --version 2>/dev/null)"; then owner=(--owner=0 --group=0 --numeric-owner); else owner=(--uid 0 --gid 0); fi
COPYFILE_DISABLE=1 tar "${owner[@]}" -C dist -czf "dist/$tarball" "$name"
if command -v sha256sum >/dev/null; then
  (cd dist && sha256sum "$tarball" >"$tarball.sha256")
else
  (cd dist && shasum -a 256 "$tarball" >"$tarball.sha256")
fi

echo ">> dist/$tarball"
tar -tzf "dist/$tarball" | sed 's/^/   /'
