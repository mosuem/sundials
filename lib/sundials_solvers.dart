// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

/// Idiomatic Dart API for SUNDIALS ODE, DAE, and nonlinear algebraic solvers
/// (CVODE/CVODES, ARKODE, IDA/IDAS, and KINSOL).
///
/// For direct low-level `@Native` C bindings, import `package:sundials_solvers/ffi.dart`.
library;

export 'src/arkode.dart';
export 'src/context.dart' hide keepAlive;
export 'src/cvode.dart' hide validateMonotonicTEval;
export 'src/exceptions.dart';
export 'src/ida.dart';
export 'src/kinsol.dart';
export 'src/linear_solver.dart' hide createNativeLinearSolver;
export 'src/matrix.dart';
export 'src/sensitivity.dart';
export 'src/vector.dart';
