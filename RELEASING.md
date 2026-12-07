# Releasing sundials_solvers

New SUNDIALS releases, the prebuilt libraries, and new versions of the package
on pub.dev are all handled by GitHub Actions. Nothing needs to be done by hand
as long as the checks pass.

## Prebuilt libraries

`artifacts-build.yml` builds SUNDIALS from the pinned, checksum-verified
upstream tarball for all 11 targets. Each target gets a single unified pure-C
shared library (`libsundials.so`, `libsundials.dylib`, or `sundials.dll`)
combining core, CVODES, ARKODE, IDAS, KINSOL, serial and manyvector `N_Vector`,
dense/band/sparse `SUNMatrix`, dense/band/Krylov `SUNLinearSolver`, and
Newton/fixed-point/auto `SUNNonlinearSolver`, with no Fortran or C++ runtime
dependencies. That makes 11 binaries plus a `SHA256SUMS.txt`.

On pull requests which touch the native build, it only builds and smoke-tests
them (including iOS simulator C smoke tests and desktop Dart smoke tests
across all 6 desktop targets). On `main`, it publishes them as an immutable
`binaries-<sundials version>-<date>-<commit>` release and opens a pull request
which pins their tag and hashes in `lib/src/hook_helpers/hashes.dart`.

`ci.yml` fails for a release version whose pinned libraries were not built
from the SUNDIALS version that `artifacts-build.yml` pins.

## Updates and releases

1. Every day, `upstream-update.yml` checks for a new SUNDIALS release. If
   there is one, it opens a pull request which updates the pinned tarball
   (version and SHA-256) and the changelog.
2. Once that is merged, `artifacts-build.yml` publishes the new libraries and
   opens the pin pull request.
3. Once the pin pull request is merged, `release.yml` opens a pull request
   which turns the `-wip` version into a release version.
4. Once that is merged, `release.yml` tags `v<version>`, and `publish.yaml`
   publishes the tag to pub.dev with pub.dev's automated publishing.

All of these bot pull requests merge themselves once the required checks pass.
Jobs which GitHub cancels because no runner picked them up are re-run by
`rerun-cancelled.yml`.

To release other changes, run `release.yml` by hand.

## Setup

- The `PR_TOKEN` repository secret holds a token with contents,
  pull-requests, and workflows write access. Pull requests created with the
  default `GITHUB_TOKEN` do not trigger CI and cannot be auto-merged, and the
  update pull request edits a workflow file. With actions write access too,
  `rerun-cancelled.yml` re-runs jobs with it, which the release job of
  `artifacts-build.yml` needs to create the release.
- Automated publishing is enabled on the pub.dev admin page of
  `sundials_solvers`, for this repository and the tag pattern `v{{version}}`.
