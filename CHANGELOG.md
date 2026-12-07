## 0.1.2-wip

- Move `path` to `dev_dependencies`, as only the tests and tools use it.

## 0.1.1

- Rewrite the README and move contributor and release docs to CONTRIBUTING.md and RELEASING.md.
- Use the prebuilt libraries of `binaries-7.9.0-20261204-ecea9eff2e90`.

## 0.1.0

- Initial release of `sundials_solvers` for Dart (targeting SUNDIALS 7.9.0).
- Raw `@Native` FFI bindings (`package:sundials_solvers/ffi.dart`) covering SUNDIALS
  core (`SUNContext`, `N_Vector`, `SUNMatrix`, `SUNLinearSolver`,
  `SUNNonlinearSolver`, `SUNAdaptController`, `SUNMemoryHelper`,
  `SUNDomEigEstimator`, `SUNAdjointCheckpointScheme`), CVODES, ARKODE
  (ERKStep, ARKStep, MRIStep, LSRKStep, SPRKStep, SplittingStep, ForcingStep),
  IDAS, and KINSOL.
- Unified single-library native asset packaging for Linux, macOS, Windows,
  Android, and iOS.
- High-level Dart API for ODE, DAE, forward sensitivity, and nonlinear system
  solving.
- Use the prebuilt libraries of `binaries-7.9.0-20261204-529bc2420575`.
