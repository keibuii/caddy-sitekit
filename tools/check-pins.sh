#!/usr/bin/env bash
# Fail unless the Caddy image is pinned by digest and every third-party action by a commit SHA
# (tags can be moved; digests and SHAs can't). Usage: tools/check-pins.sh [repo root]
set -euo pipefail
cd "${1:-$(dirname "$0")/..}"
fail=0
grep -Eq '^[[:space:]]*image:[[:space:]]*caddy:[^@[:space:]]+@sha256:[0-9a-f]{64}' docker-compose.yml \
  || { echo "docker-compose.yml: pin the image by digest (caddy:X.Y.Z@sha256:...)"; fail=1; }
while IFS= read -r line; do
  echo "not pinned by commit SHA: $line"; fail=1
done < <(grep -HnE '^[[:space:]]*-?[[:space:]]*uses:[[:space:]]*[^.[:space:]][^@[:space:]]*@' .github/workflows/*.yml \
  | grep -vE '@[0-9a-f]{40}([[:space:]]|$)' || true)
exit "$fail"
