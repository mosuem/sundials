# sundials_solvers

[![pub package](https://img.shields.io/pub/v/sundials_solvers.svg)](https://pub.dev/packages/sundials_solvers)
[![pub points](https://img.shields.io/pub/points/sundials_solvers)](https://pub.dev/packages/sundials_solvers/score)
[![CI](https://github.com/mosuem/sundials/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/mosuem/sundials/actions/workflows/ci.yml)
[![Binaries](https://github.com/mosuem/sundials/actions/workflows/artifacts-build.yml/badge.svg?branch=main)](https://github.com/mosuem/sundials/actions/workflows/artifacts-build.yml)
[![Update SUNDIALS](https://github.com/mosuem/sundials/actions/workflows/upstream-update.yml/badge.svg)](https://github.com/mosuem/sundials/actions/workflows/upstream-update.yml)
[![Publish](https://github.com/mosuem/sundials/actions/workflows/publish.yaml/badge.svg)](https://github.com/mosuem/sundials/actions/workflows/publish.yaml)

Dart bindings for [SUNDIALS](https://computing.llnl.gov/projects/sundials) 7.9.0
from Lawrence Livermore National Laboratory (CVODES, ARKODE, IDAS, and KINSOL),
plus a high-level solver API on top of them. The native library is shipped
through Dart native code assets. Licensed under BSD-3-Clause.

## Features

- A high-level API in `package:sundials_solvers/sundials_solvers.dart` covering CVODES (BDF and
  Adams-Moulton ODE solvers), ARKODE (explicit, implicit, and IMEX Runge-Kutta
  methods), IDAS (DAE solver with `calcIc` for consistent initial conditions),
  and KINSOL (Newton, line-search, Picard, and fixed-point nonlinear solvers
  with Anderson acceleration).
- Linear solvers for dense, banded, and matrix-free Krylov methods (SPGMR,
  SPFGMR, SPBCGS, and SPTFQMR).
- Rootfinding and optional analytical Jacobian callbacks.
- Zero-copy `Float64List` views over native `N_Vector` storage. Native memory is
  freed by a `NativeFinalizer`, or earlier by calling `dispose()`, which is safe
  to call more than once.
- Isolate safety through per-solver `SUNContext` instances.
- Raw FFI bindings for SUNDIALS core, NVector, SUNMatrix, SUNLinearSolver,
  SUNNonlinearSolver, SUNAdaptController, CVODES, ARKODE, IDAS, and KINSOL in
  `package:sundials_solvers/ffi.dart`.

## Build hook modes

The build hook is configured under `hooks.user_defines.sundials_solvers`:

- `fetch` (default) downloads the prebuilt shared library from the
  `mosuem/sundials` GitHub releases and verifies its SHA-256.
- `system` loads the `sundials` shared library installed on the system
  (`DynamicLoadingSystem`), with an optional `library` override.
- `local` bundles a locally built shared library from `localPath` (directory) or
  `localLibraryPath` (file).

To use a system install:

```yaml
# pubspec.yaml of the application (or workspace root)
hooks:
  user_defines:
    sundials_solvers:
      buildMode: system
      # Optional override (library name or absolute path):
      # library: /usr/local/lib/libsundials.so
```

To bundle a local build:

```yaml
hooks:
  user_defines:
    sundials_solvers:
      buildMode: local
      localPath: path/to/libs/
      # Or specify the file directly:
      # localLibraryPath: path/to/libsundials.so
```

## Status

Pre-release. All SUNDIALS modules are linked into a single unified pure-C shared
library across all 11 supported targets (11 binaries plus `SHA256SUMS.txt`),
with no Fortran or C++ runtime dependencies.

They are published as
[GitHub releases](https://github.com/mosuem/sundials/releases) and pinned by tag
and SHA-256 in `lib/src/hook_helpers/hashes.dart`. The default `fetch` mode
downloads and verifies them for you.

## Automated updates

Updating to a new SUNDIALS release needs no manual steps until publishing:

- `upstream-update.yml` runs weekly and opens a PR when there is a new SUNDIALS
  release. The PR updates the pinned upstream tarball (version and SHA-256) and
  the changelog. `artifacts-build.yml` builds and smoke-tests all 11 targets on
  that PR.
- Once that PR is merged, `artifacts-build.yml` publishes the libraries as an
  immutable `binaries-<sundials version>-<date>-<commit>` release and opens a
  second PR which pins their hashes in `lib/src/hook_helpers/hashes.dart`.
- Both bot PRs merge themselves through GitHub auto-merge once the required
  checks pass.
- On every PR, `health.yaml` runs
  [dart_apitool](https://pub.dev/packages/dart_apitool) against the latest
  version on pub.dev to check that the version in `pubspec.yaml` is bumped
  enough for the API changes. It also checks the changelog.
- `ci.yml` fails for a release version whose pinned binaries do not match the
  pinned SUNDIALS version.

The bot PRs need the `PR_TOKEN` repository secret, a token with contents,
pull-requests, and workflows write access. Without it, the update PR cannot be
pushed (it edits a workflow file), and the PRs do not trigger CI and cannot be
auto-merged.

Releases happen the same way. Once a pin PR lands, `release.yml` opens a PR
which turns the `-wip` version into a release version, and it merges itself like
the others. The release version on main then gets a `v<version>` tag, and
`publish.yaml` publishes that tag to pub.dev through pub.dev's automated
publishing. To release other changes, run `release.yml` by hand.

## Example

A runnable tour is in
[`example/sundials_solvers_example.dart`](example/sundials_solvers_example.dart)
(`dart run example/sundials_solvers_example.dart`).

```dart
import 'package:sundials_solvers/sundials_solvers.dart';

void main() {
  final result = solveOde(
    t0: 0.0,
    y0: [1.0],
    tEval: [0.0, 1.0, 2.0],
    rhs: (t, y, ydot) {
      ydot[0] = -0.5 * y[0];
    },
  );
  for (var i = 0; i < result.t.length; i++) {
    print('t=${result.t[i]}: y=${result.y[i][0]}');
  }
}
```

## Testing

`dart test` runs three layers of tests:

- `test/hook_test.dart` covers the build hook modes, downloading and caching,
  and the SHA-256 checks.
- `test/ffi_smoke_test.dart` and `test/sundials_api_test.dart` are smoke tests
  for the binding ABI and the high-level API.
- `test/conformance/` is a differential suite (tags `tier1`..`tier4`). It
  compares SUNDIALS ODE, DAE, and nonlinear solver results against SciPy via
  `tool/oracle/oracle.py`, and checks numerical invariants (conservation,
  residuals, and root accuracy).

The conformance tests need Python 3 with `numpy` and `scipy`. If that is not the
`python3` on `PATH`, point `ORACLE_PYTHON` at the right interpreter:

```sh
python3 -m pip install numpy scipy
ORACLE_PYTHON="$(command -v python3)" dart test
dart test -t tier1          # a single tier
```
