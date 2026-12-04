#!/usr/bin/env bash
# Downloads the pinned upstream SUNDIALS source release and verifies its
# SHA-256 before extracting it.
#
# Usage: fetch_sundials.sh <dest-dir>
# Environment: SUNDIALS_VERSION, SUNDIALS_SHA256 (set by the workflow).
set -euo pipefail

dest="$1"
: "${SUNDIALS_VERSION:?SUNDIALS_VERSION must be set}"
: "${SUNDIALS_SHA256:?SUNDIALS_SHA256 must be set}"

tarball="sundials-${SUNDIALS_VERSION}.tar.gz"
url="https://github.com/LLNL/sundials/releases/download/v${SUNDIALS_VERSION}/${tarball}"

curl -fsSL --retry 5 --retry-delay 5 -o "$tarball" "$url"

if command -v sha256sum >/dev/null 2>&1; then
  actual="$(sha256sum "$tarball" | awk '{print $1}')"
else
  actual="$(shasum -a 256 "$tarball" | awk '{print $1}')"
fi
if [[ "$actual" != "$SUNDIALS_SHA256" ]]; then
  echo "SHA-256 mismatch for ${tarball}: expected ${SUNDIALS_SHA256}, got ${actual}" >&2
  exit 1
fi
echo "Verified ${tarball} (sha256 ${actual})"

rm -rf "$dest"
mkdir -p "$dest"
tar -xzf "$tarball" -C "$dest" --strip-components=1
rm -f "$tarball"
