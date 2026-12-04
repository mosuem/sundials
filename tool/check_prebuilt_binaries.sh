#!/usr/bin/env bash
# Checks that the prebuilt libraries pinned in lib/src/hook_helpers/hashes.dart
# were built from the upstream SUNDIALS release that artifacts-build.yml pins.
#
# After an upstream update lands, artifacts-build.yml builds new libraries and
# opens a pull request that pins them. A release of the package must not ship
# missing or stale SUNDIALS binaries, so this fails once pubspec.yaml has a
# release version (no `-wip` suffix), and only warns before that.
#
# Needs `gh` (with GH_TOKEN in CI) to read the release notes of the pinned tag.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
repo="${GITHUB_REPOSITORY:-mosuem/sundials}"

upstream="$(sed -nE "s/^  SUNDIALS_VERSION: '([^']+)'$/\1/p" .github/workflows/artifacts-build.yml)"
tag="$(sed -nE "s/^const String version = '([^']+)';$/\1/p" lib/src/hook_helpers/hashes.dart)"
package_version="$(sed -nE 's/^version: *([^ ]+) *$/\1/p' pubspec.yaml)"
if [[ -z "$upstream" || -z "$tag" || -z "$package_version" ]]; then
  echo "::error::Could not read the upstream version, pinned tag, or package version."
  exit 1
fi

if ! notes="$(gh release view "$tag" --repo "$repo" --json body --jq .body 2>&1)"; then
  message="Pinned release $tag was not found in $repo (${notes}). Run artifacts-build.yml on main and merge the pull request that pins the binaries."
  if [[ "$package_version" == *-wip ]]; then
    echo "::warning::$message"
    exit 0
  fi
  echo "::error::$message A release ($package_version) must not ship unpinned or missing binaries."
  exit 1
fi

pattern="SUNDIALS ${upstream//./\\.}([^0-9.]|$)"
if grep -qE "$pattern" <<<"$notes"; then
  echo "The pinned release $tag was built from SUNDIALS $upstream."
  exit 0
fi

message="The pinned release $tag was not built from SUNDIALS $upstream (see its release notes). Merge the pull request that pins the new binaries, or run artifacts-build.yml on main."
if [[ "$package_version" == *-wip ]]; then
  echo "::warning::$message"
  exit 0
fi
echo "::error::$message A release ($package_version) must not ship stale binaries."
exit 1
