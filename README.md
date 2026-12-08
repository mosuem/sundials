# sundials_solvers

[![pub package](https://img.shields.io/pub/v/sundials_solvers.svg)](https://pub.dev/packages/sundials_solvers)
[![pub points](https://img.shields.io/pub/points/sundials_solvers)](https://pub.dev/packages/sundials_solvers/score)
[![CI](https://github.com/mosuem/sundials/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/mosuem/sundials/actions/workflows/ci.yml)
[![Binaries](https://github.com/mosuem/sundials/actions/workflows/artifacts-build.yml/badge.svg?branch=main)](https://github.com/mosuem/sundials/actions/workflows/artifacts-build.yml)
[![Update SUNDIALS](https://github.com/mosuem/sundials/actions/workflows/upstream-update.yml/badge.svg)](https://github.com/mosuem/sundials/actions/workflows/upstream-update.yml)
[![Publish](https://github.com/mosuem/sundials/actions/workflows/publish.yaml/badge.svg)](https://github.com/mosuem/sundials/actions/workflows/publish.yaml)

ODE, DAE, and nonlinear equation solvers for Dart, backed by
[SUNDIALS](https://computing.llnl.gov/projects/sundials) (CVODES, ARKODE,
IDAS, and KINSOL). Prebuilt libraries for all platforms ship through Dart
native assets, so `dart pub add sundials_solvers` is all it takes - no system
install needed.

## Why sundials_solvers?

- Covers the four core SUNDIALS solvers: CVODES (stiff BDF and non-stiff
  Adams-Moulton ODEs), ARKODE (explicit, implicit, and IMEX Runge-Kutta),
  IDAS (differential-algebraic equations with `calcIc` for consistent initial
  conditions), and KINSOL (Newton, line-search, Picard, and fixed-point
  nonlinear solvers with Anderson acceleration).
- Dense, banded, and matrix-free Krylov linear solvers (SPGMR, SPFGMR, SPBCGS,
  and SPTFQMR), with optional analytical Jacobian and rootfinding callbacks.
- Forward sensitivity analysis with CVODES (`ForwardSensitivity`), for the
  derivatives of the solution with respect to the parameters of the model,
  from finite differences or an analytical sensitivity right-hand side.
- One-shot helpers such as `solveOde` and `solveNonlinear`, plus reusable
  solver instances (`CvodeSolver`, `ArkodeSolver`, `IdaSolver`,
  `KinsolSolver`) with zero-copy `Float64List` views over native `N_Vector`
  storage, freed by a finalizer or earlier with `dispose()`.
- Solvers can run concurrently across isolates, as each solver uses its own
  `SUNContext`.
- Raw bindings to SUNDIALS core, NVector, SUNMatrix, SUNLinearSolver,
  SUNNonlinearSolver, CVODES, ARKODE, IDAS, and KINSOL in
  `package:sundials_solvers/ffi.dart`.
- A differential test suite checks the solvers against SciPy and analytical
  solutions.

## Quick start

```bash
dart pub add sundials_solvers
```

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

The one-shot helpers allocate and free the native solver on every call. To
step repeatedly or re-solve with different initial conditions, keep a
`CvodeSolver` (or `ArkodeSolver`, `IdaSolver`, `KinsolSolver`) around, call
`reInit(...)`, and call `dispose()` when done.

[`example/sundials_solvers_example.dart`](example/sundials_solvers_example.dart)
has a longer tour covering CVODE, CVODES sensitivities, ARKODE IMEX, IDA, and
KINSOL, and the
[API reference](https://pub.dev/documentation/sundials_solvers/latest/) covers
everything else.

## Platforms

The package ships a single unified pure-C SUNDIALS shared library (no Fortran
or C++ runtime dependencies) for Android (arm64, x64), iOS (arm64, arm64 and
x64 simulators), Linux (arm64, x64), macOS (arm64, x64), and Windows (arm64,
x64). It is downloaded during the first build, checked against pinned SHA-256
hashes, and cached.

To use a unified SUNDIALS shared library installed on the system instead, set
the build mode in the `pubspec.yaml` of your app:

```yaml
hooks:
  user_defines:
    sundials_solvers:
      buildMode: system
      # Optional, library name or absolute path:
      # library: /usr/local/lib/libsundials.so
```

`buildMode: local` bundles your own build instead, from `localLibraryPath` or
from a `localPath` directory.

## Tree-shaking

When linking is enabled (`dart build cli`, and Flutter profile and release
builds), the package links its SUNDIALS library from a static library with
only the functions your app uses. The Dart compiler records which bindings the
app calls, and the link hook keeps those plus what they need internally. As
SUNDIALS is modular, this leaves out the solvers your app does not use. For an
app which only uses `solveOde` with CVODE, the bundled library shrinks from
1.5 MB to 160 KB on Linux x64.

- Linking needs a C toolchain for the target (Clang or GCC, Xcode, MSVC, or
  the Android NDK). Without one, for example when cross-compiling, the package
  bundles the prebuilt dynamic library instead and prints a warning.
- Only the default `fetch` build mode is tree-shaken, `system` and `local`
  always use the given dynamic library.
- Without recorded uses, for example with `flutter config
  --no-enable-record-use`, all functions are kept.
- To pass the address of `N_VDestroy` or `SUNMatDestroy` to a
  `NativeFinalizer`, use `sundialsAddresses` from
  `package:sundials_solvers/ffi.dart` rather than `Native.addressOf`, which is
  not recorded, so the function might be missing from the library.

## License

BSD-3-Clause, same as SUNDIALS.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for running the tests and regenerating
bindings, and [RELEASING.md](RELEASING.md) for how SUNDIALS updates and
releases are automated.
