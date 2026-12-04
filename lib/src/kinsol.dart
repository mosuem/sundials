// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

import 'bindings/sundials_bindings.g.dart' as raw;
import 'context.dart';
import 'exceptions.dart';
import 'linear_solver.dart';
import 'matrix.dart';
import 'vector.dart';

/// Nonlinear algebraic residual callback $F(u) = 0$ (or fixed-point mapping
/// $G(u) = u$ when using [KinsolStrategy.fixedPoint]).
///
/// Write the output into [fval]. Do not retain either zero-copy [Float64List]
/// view past the end of the call.
typedef NonlinearSysFn = void Function(Float64List u, Float64List fval);

/// Analytical dense Jacobian callback $J = \partial F / \partial u$ for
/// KINSOL.
typedef NonlinearDenseJacFn =
    void Function(Float64List u, Float64List fu, DenseJacobianView jac);

/// Analytical banded Jacobian callback $J = \partial F / \partial u$ for
/// KINSOL.
typedef NonlinearBandJacFn =
    void Function(Float64List u, Float64List fu, BandJacobianView jac);

/// Globalization / iteration strategy used by [KinsolSolver].
enum KinsolStrategy {
  /// Basic Newton iteration without line search (`KIN_NONE`).
  newton,

  /// Inexact Newton with backtracking line search (`KIN_LINESEARCH`).
  lineSearch,

  /// Picard iteration with optional Anderson acceleration (`KIN_PICARD`).
  picard,

  /// Fixed-point iteration $u = G(u)$ with optional Anderson acceleration
  /// (`KIN_FP`). Does not require a linear solver.
  fixedPoint,
}

/// Runtime statistics reported by [KinsolSolver.getStats].
@immutable
final class KinsolStats {
  /// Creates an immutable snapshot of KINSOL statistics.
  const KinsolStats({
    required this.numNonlinSolvIters,
    required this.numFuncEvals,
    required this.numBetaCondFails,
    required this.numBacktrackOps,
    required this.funcNorm,
    required this.stepLength,
  });

  /// Number of nonlinear iterations performed.
  final int numNonlinSolvIters;

  /// Number of system function evaluations.
  final int numFuncEvals;

  /// Number of beta-condition failures during line search.
  final int numBetaCondFails;

  /// Number of line-search backtrack operations.
  final int numBacktrackOps;

  /// Scaled residual norm at the returned solution.
  final double funcNorm;

  /// Scaled Euclidean length of the final step.
  final double stepLength;

  @override
  String toString() =>
      'KinsolStats(iters: $numNonlinSolvIters, funcEvals: $numFuncEvals, '
      'betaCondFails: $numBetaCondFails, backtracks: $numBacktrackOps, '
      'funcNorm: $funcNorm, stepLength: $stepLength)';
}

/// Solution and statistics produced by [KinsolSolver.solve] or
/// [solveNonlinear].
@immutable
final class NonlinearSolution {
  /// Creates an immutable [NonlinearSolution].
  const NonlinearSolution({
    required this.u,
    required this.residualNorm,
    required this.status,
    required this.stats,
  });

  /// Solution vector $u$.
  final Float64List u;

  /// Scaled residual norm $\|F(u)\|$ at [u].
  final double residualNorm;

  /// Non-negative KINSOL return code (`KIN_SUCCESS`, `KIN_INITIAL_GUESS_OK`,
  /// or `KIN_STEP_LT_STPTOL`).
  final int status;

  /// Final solver statistics.
  final KinsolStats stats;
}

typedef _NativeKinSysFn =
    ffi.Int Function(
      raw.N_Vector u,
      raw.N_Vector fval,
      ffi.Pointer<ffi.Void> userData,
    );

typedef _NativeKinJacFn =
    ffi.Int Function(
      raw.N_Vector u,
      raw.N_Vector fu,
      raw.SUNMatrix jac,
      ffi.Pointer<ffi.Void> userData,
      raw.N_Vector tmp1,
      raw.N_Vector tmp2,
    );

final class _KinsolResources {
  _KinsolResources({
    required this.context,
    required this.ownsContext,
    required this.memCell,
  });

  final SundialsContext context;
  final bool ownsContext;
  final ffi.Pointer<ffi.Pointer<ffi.Void>> memCell;

  raw.N_Vector uVec = ffi.nullptr;
  raw.N_Vector uScaleVec = ffi.nullptr;
  raw.N_Vector fScaleVec = ffi.nullptr;
  raw.SUNMatrix matrix = ffi.nullptr;
  raw.SUNLinearSolver linearSolver = ffi.nullptr;

  ffi.NativeCallable<_NativeKinSysFn>? sysCallable;
  ffi.NativeCallable<_NativeKinJacFn>? jacCallable;

  Object? pendingError;
  StackTrace? pendingStackTrace;
  bool disposed = false;

  void clearPendingError() {
    pendingError = null;
    pendingStackTrace = null;
  }

  void rethrowPendingErrorIfAny() {
    final err = pendingError;
    if (err != null) {
      final st = pendingStackTrace ?? StackTrace.current;
      clearPendingError();
      Error.throwWithStackTrace(err, st);
    }
  }

  void dispose() {
    if (disposed) {
      return;
    }
    disposed = true;
    if (memCell.value != ffi.nullptr) {
      raw.KINFree(memCell);
    }
    calloc.free(memCell);
    if (linearSolver != ffi.nullptr) {
      raw.SUNLinSolFree(linearSolver);
      linearSolver = ffi.nullptr;
    }
    if (matrix != ffi.nullptr) {
      raw.SUNMatDestroy(matrix);
      matrix = ffi.nullptr;
    }
    if (fScaleVec != ffi.nullptr) {
      raw.N_VDestroy(fScaleVec);
      fScaleVec = ffi.nullptr;
    }
    if (uScaleVec != ffi.nullptr) {
      raw.N_VDestroy(uScaleVec);
      uScaleVec = ffi.nullptr;
    }
    if (uVec != ffi.nullptr) {
      raw.N_VDestroy(uVec);
      uVec = ffi.nullptr;
    }
    sysCallable?.close();
    sysCallable = null;
    jacCallable?.close();
    jacCallable = null;
    if (ownsContext) {
      context.dispose();
    }
  }
}

/// High-level KINSOL nonlinear algebraic system solver for $F(u) = 0$ (Newton,
/// line-search Newton, Picard, and Anderson-accelerated fixed-point methods).
final class KinsolSolver implements ffi.Finalizable {
  /// Creates and initializes a [KinsolSolver] for a system of dimension [size].
  factory KinsolSolver({
    required int size,
    required NonlinearSysFn system,
    KinsolStrategy strategy = KinsolStrategy.lineSearch,
    LinearSolverConfig linearSolver = const DenseLinearSolver(),
    NonlinearDenseJacFn? denseJac,
    NonlinearBandJacFn? bandJac,
    double? funcNormTol,
    double? scaledStepTol,
    int maxIterations = 200,
    int? andersonDepth,
    double? damping,
    Float64List? constraints,
    SundialsContext? context,
  }) {
    if (size <= 0) {
      throw ArgumentError.value(size, 'size', 'Must be positive.');
    }
    if (denseJac != null && bandJac != null) {
      throw ArgumentError('Cannot specify both denseJac and bandJac.');
    }
    if (strategy == KinsolStrategy.fixedPoint &&
        (denseJac != null || bandJac != null)) {
      throw ArgumentError(
        'KinsolStrategy.fixedPoint does not use Jacobian callbacks.',
      );
    }
    if (denseJac != null && linearSolver is! DenseLinearSolver) {
      throw ArgumentError(
        'denseJac requires linearSolver: DenseLinearSolver().',
      );
    }
    if (bandJac != null && linearSolver is! BandLinearSolver) {
      throw ArgumentError(
        'bandJac requires linearSolver: BandLinearSolver(...).',
      );
    }
    if (funcNormTol != null && (funcNormTol < 0 || !funcNormTol.isFinite)) {
      throw ArgumentError.value(
        funcNormTol,
        'funcNormTol',
        'Must be finite and >= 0.',
      );
    }
    if (scaledStepTol != null &&
        (scaledStepTol < 0 || !scaledStepTol.isFinite)) {
      throw ArgumentError.value(
        scaledStepTol,
        'scaledStepTol',
        'Must be finite and >= 0.',
      );
    }
    if (maxIterations <= 0) {
      throw ArgumentError.value(
        maxIterations,
        'maxIterations',
        'Must be positive.',
      );
    }
    if (andersonDepth != null && andersonDepth < 0) {
      throw ArgumentError.value(
        andersonDepth,
        'andersonDepth',
        'Must be >= 0.',
      );
    }
    if (damping != null &&
        (damping <= 0.0 || damping > 1.0 || !damping.isFinite)) {
      throw ArgumentError.value(damping, 'damping', 'Must be in (0.0, 1.0].');
    }
    if (constraints != null && constraints.length != size) {
      throw ArgumentError.value(
        constraints.length,
        'constraints',
        'Expected length $size, got ${constraints.length}.',
      );
    }

    final ownsContext = context == null;
    final ctx = context ?? SundialsContext();
    final memCell = calloc<ffi.Pointer<ffi.Void>>();
    final resources = _KinsolResources(
      context: ctx,
      ownsContext: ownsContext,
      memCell: memCell,
    );

    try {
      ctx.clearLastError();
      final uVec = raw.N_VNew_Serial(size, ctx.pointer);
      final uScaleVec = raw.N_VNew_Serial(size, ctx.pointer);
      final fScaleVec = raw.N_VNew_Serial(size, ctx.pointer);
      if (uVec == ffi.nullptr ||
          uScaleVec == ffi.nullptr ||
          fScaleVec == ffi.nullptr) {
        if (uVec != ffi.nullptr) {
          raw.N_VDestroy(uVec);
        }
        if (uScaleVec != ffi.nullptr) {
          raw.N_VDestroy(uScaleVec);
        }
        if (fScaleVec != ffi.nullptr) {
          raw.N_VDestroy(fScaleVec);
        }
        throw const SundialsException(
          solver: 'KINSOL',
          operation: 'N_VNew_Serial',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to allocate KINSOL vectors.',
        );
      }
      resources.uVec = uVec;
      resources.uScaleVec = uScaleVec;
      resources.fScaleVec = fScaleVec;
      raw.N_VConst(0.0, uVec);
      raw.N_VConst(1.0, uScaleVec);
      raw.N_VConst(1.0, fScaleVec);

      final mem = raw.KINCreate(ctx.pointer);
      if (mem == ffi.nullptr) {
        throw SundialsException(
          solver: 'KINSOL',
          operation: 'KINCreate',
          code: raw.KIN_MEM_FAIL,
          message: 'Failed to allocate KINSOL memory.',
          detail: ctx.lastErrorMessage,
        );
      }
      memCell.value = mem;

      // KINSetMAA must be called before KINInit to allocate Anderson
      // acceleration workspace on initialization.
      if (andersonDepth != null) {
        checkSundialsCode(
          raw.KINSetMAA(mem, andersonDepth),
          solver: 'KINSOL',
          operation: 'KINSetMAA',
          detail: ctx.lastErrorMessage,
        );
      }

      final sysCallable = ffi.NativeCallable<_NativeKinSysFn>.isolateLocal((
        raw.N_Vector u,
        raw.N_Vector fval,
        ffi.Pointer<ffi.Void> userData,
      ) {
        try {
          final uView = raw.N_VGetArrayPointer(u).asTypedList(size);
          final fView = raw.N_VGetArrayPointer(fval).asTypedList(size);
          system(uView, fView);
          return 0;
        } catch (error, stackTrace) {
          resources.pendingError = error;
          resources.pendingStackTrace = stackTrace;
          return -1;
        }
      }, exceptionalReturn: -1);
      resources.sysCallable = sysCallable;

      checkSundialsCode(
        raw.KINInit(mem, sysCallable.nativeFunction, uVec),
        solver: 'KINSOL',
        operation: 'KINInit',
        detail: ctx.lastErrorMessage,
      );

      if (strategy != KinsolStrategy.fixedPoint) {
        final lsPair = createNativeLinearSolver(
          config: linearSolver,
          size: size,
          template: uVec,
          context: ctx,
        );
        resources.matrix = lsPair.matrix;
        resources.linearSolver = lsPair.solver;

        checkSundialsCode(
          raw.KINSetLinearSolver(mem, lsPair.solver, lsPair.matrix),
          solver: 'KINSOL',
          operation: 'KINSetLinearSolver',
          detail: ctx.lastErrorMessage,
        );

        if (denseJac != null) {
          final jacCallable = ffi.NativeCallable<_NativeKinJacFn>.isolateLocal((
            raw.N_Vector u,
            raw.N_Vector fu,
            raw.SUNMatrix jac,
            ffi.Pointer<ffi.Void> userData,
            raw.N_Vector tmp1,
            raw.N_Vector tmp2,
          ) {
            try {
              final uView = raw.N_VGetArrayPointer(u).asTypedList(size);
              final fuView = raw.N_VGetArrayPointer(fu).asTypedList(size);
              final jacView = DenseJacobianView.fromPointer(jac);
              denseJac(uView, fuView, jacView);
              return 0;
            } catch (error, stackTrace) {
              resources.pendingError = error;
              resources.pendingStackTrace = stackTrace;
              return -1;
            }
          }, exceptionalReturn: -1);
          resources.jacCallable = jacCallable;
          checkSundialsCode(
            raw.KINSetJacFn(mem, jacCallable.nativeFunction),
            solver: 'KINSOL',
            operation: 'KINSetJacFn',
            detail: ctx.lastErrorMessage,
          );
        } else if (bandJac != null) {
          final jacCallable = ffi.NativeCallable<_NativeKinJacFn>.isolateLocal((
            raw.N_Vector u,
            raw.N_Vector fu,
            raw.SUNMatrix jac,
            ffi.Pointer<ffi.Void> userData,
            raw.N_Vector tmp1,
            raw.N_Vector tmp2,
          ) {
            try {
              final uView = raw.N_VGetArrayPointer(u).asTypedList(size);
              final fuView = raw.N_VGetArrayPointer(fu).asTypedList(size);
              final jacView = BandJacobianView.fromPointer(jac);
              bandJac(uView, fuView, jacView);
              return 0;
            } catch (error, stackTrace) {
              resources.pendingError = error;
              resources.pendingStackTrace = stackTrace;
              return -1;
            }
          }, exceptionalReturn: -1);
          resources.jacCallable = jacCallable;
          checkSundialsCode(
            raw.KINSetJacFn(mem, jacCallable.nativeFunction),
            solver: 'KINSOL',
            operation: 'KINSetJacFn',
            detail: ctx.lastErrorMessage,
          );
        }
      }

      if (funcNormTol != null) {
        checkSundialsCode(
          raw.KINSetFuncNormTol(mem, funcNormTol),
          solver: 'KINSOL',
          operation: 'KINSetFuncNormTol',
          detail: ctx.lastErrorMessage,
        );
      }
      if (scaledStepTol != null) {
        checkSundialsCode(
          raw.KINSetScaledStepTol(mem, scaledStepTol),
          solver: 'KINSOL',
          operation: 'KINSetScaledStepTol',
          detail: ctx.lastErrorMessage,
        );
      }
      checkSundialsCode(
        raw.KINSetNumMaxIters(mem, maxIterations),
        solver: 'KINSOL',
        operation: 'KINSetNumMaxIters',
        detail: ctx.lastErrorMessage,
      );
      if (damping != null) {
        checkSundialsCode(
          raw.KINSetDamping(mem, damping),
          solver: 'KINSOL',
          operation: 'KINSetDamping',
          detail: ctx.lastErrorMessage,
        );
      }
      if (constraints != null) {
        final cVec = SundialsVector.fromList(constraints, context: ctx);
        try {
          checkSundialsCode(
            raw.KINSetConstraints(mem, cVec.pointer),
            solver: 'KINSOL',
            operation: 'KINSetConstraints',
            detail: ctx.lastErrorMessage,
          );
        } finally {
          cVec.dispose();
        }
      }

      return KinsolSolver._(resources, size: size, strategy: strategy);
    } catch (_) {
      resources.dispose();
      rethrow;
    }
  }

  KinsolSolver._(
    this._resources, {
    required this.size,
    required this.strategy,
  }) {
    _finalizer.attach(this, _resources, detach: this);
  }

  static final Finalizer<_KinsolResources> _finalizer =
      Finalizer<_KinsolResources>((resources) => resources.dispose());

  final _KinsolResources _resources;

  /// Number of unknowns in the nonlinear system.
  final int size;

  /// Globalization / iteration strategy configured for this solver.
  final KinsolStrategy strategy;

  /// Whether [dispose] has been called on this solver.
  bool get isDisposed => _resources.disposed;

  /// Solves the nonlinear system starting from [initialGuess].
  ///
  /// Optional positive diagonal scaling vectors [uScale] and [fScale] default
  /// to vectors of ones.
  NonlinearSolution solve(
    List<double> initialGuess, {
    List<double>? uScale,
    List<double>? fScale,
  }) {
    _ensureNotDisposed();
    if (initialGuess.length != size) {
      throw ArgumentError.value(
        initialGuess.length,
        'initialGuess',
        'Expected length $size, got ${initialGuess.length}.',
      );
    }
    if (uScale != null && uScale.length != size) {
      throw ArgumentError.value(
        uScale.length,
        'uScale',
        'Expected length $size, got ${uScale.length}.',
      );
    }
    if (fScale != null && fScale.length != size) {
      throw ArgumentError.value(
        fScale.length,
        'fScale',
        'Expected length $size, got ${fScale.length}.',
      );
    }

    _resources.context.clearLastError();
    _resources.clearPendingError();

    raw.N_VGetArrayPointer(
      _resources.uVec,
    ).asTypedList(size).setAll(0, initialGuess);
    if (uScale != null) {
      raw.N_VGetArrayPointer(
        _resources.uScaleVec,
      ).asTypedList(size).setAll(0, uScale);
    } else {
      raw.N_VConst(1.0, _resources.uScaleVec);
    }
    if (fScale != null) {
      raw.N_VGetArrayPointer(
        _resources.fScaleVec,
      ).asTypedList(size).setAll(0, fScale);
    } else {
      raw.N_VConst(1.0, _resources.fScaleVec);
    }

    final strategyCode = switch (strategy) {
      KinsolStrategy.newton => raw.KIN_NONE,
      KinsolStrategy.lineSearch => raw.KIN_LINESEARCH,
      KinsolStrategy.picard => raw.KIN_PICARD,
      KinsolStrategy.fixedPoint => raw.KIN_FP,
    };

    final rc = raw.KINSol(
      _resources.memCell.value,
      _resources.uVec,
      strategyCode,
      _resources.uScaleVec,
      _resources.fScaleVec,
    );
    keepAlive(this);
    _resources.rethrowPendingErrorIfAny();

    if (rc < 0) {
      checkSundialsCode(
        rc,
        solver: 'KINSOL',
        operation: 'KINSol',
        detail: _resources.context.lastErrorMessage,
      );
    }

    final stats = getStats();
    final solutionU = Float64List.fromList(
      raw.N_VGetArrayPointer(_resources.uVec).asTypedList(size),
    );
    keepAlive(this);
    return NonlinearSolution(
      u: solutionU,
      residualNorm: stats.funcNorm,
      status: rc,
      stats: stats,
    );
  }

  /// Queries KINSOL solver statistics from the most recent [solve] call.
  KinsolStats getStats() {
    _ensureNotDisposed();
    return using((arena) {
      final mem = _resources.memCell.value;
      final nIters = arena<ffi.Long>();
      final nFuncEvals = arena<ffi.Long>();
      final nBetaFails = arena<ffi.Long>();
      final nBacktracks = arena<ffi.Long>();
      final funcNorm = arena<raw.sunrealtype>();
      final stepLength = arena<raw.sunrealtype>();

      checkSundialsCode(
        raw.KINGetNumNonlinSolvIters(mem, nIters),
        solver: 'KINSOL',
        operation: 'KINGetNumNonlinSolvIters',
      );
      checkSundialsCode(
        raw.KINGetNumFuncEvals(mem, nFuncEvals),
        solver: 'KINSOL',
        operation: 'KINGetNumFuncEvals',
      );
      checkSundialsCode(
        raw.KINGetNumBetaCondFails(mem, nBetaFails),
        solver: 'KINSOL',
        operation: 'KINGetNumBetaCondFails',
      );
      checkSundialsCode(
        raw.KINGetNumBacktrackOps(mem, nBacktracks),
        solver: 'KINSOL',
        operation: 'KINGetNumBacktrackOps',
      );
      checkSundialsCode(
        raw.KINGetFuncNorm(mem, funcNorm),
        solver: 'KINSOL',
        operation: 'KINGetFuncNorm',
      );
      checkSundialsCode(
        raw.KINGetStepLength(mem, stepLength),
        solver: 'KINSOL',
        operation: 'KINGetStepLength',
      );
      keepAlive(this);

      return KinsolStats(
        numNonlinSolvIters: nIters.value,
        numFuncEvals: nFuncEvals.value,
        numBetaCondFails: nBetaFails.value,
        numBacktrackOps: nBacktracks.value,
        funcNorm: funcNorm.value,
        stepLength: stepLength.value,
      );
    });
  }

  /// Frees all native resources owned by this solver.
  ///
  /// Safe to call multiple times (idempotent).
  void dispose() {
    if (_resources.disposed) {
      return;
    }
    _finalizer.detach(this);
    _resources.dispose();
  }

  void _ensureNotDisposed() {
    if (_resources.disposed) {
      throw StateError('KinsolSolver has already been disposed.');
    }
  }
}

/// Convenience one-shot wrapper that creates a [KinsolSolver], solves the
/// nonlinear system starting from [initialGuess], and disposes the solver
/// before returning.
NonlinearSolution solveNonlinear({
  required List<double> initialGuess,
  required NonlinearSysFn system,
  KinsolStrategy strategy = KinsolStrategy.lineSearch,
  LinearSolverConfig linearSolver = const DenseLinearSolver(),
  NonlinearDenseJacFn? denseJac,
  NonlinearBandJacFn? bandJac,
  double? funcNormTol,
  double? scaledStepTol,
  int maxIterations = 200,
  int? andersonDepth,
  double? damping,
  Float64List? constraints,
  List<double>? uScale,
  List<double>? fScale,
  SundialsContext? context,
}) {
  if (initialGuess.isEmpty) {
    throw ArgumentError.value(
      initialGuess.length,
      'initialGuess',
      'Must not be empty.',
    );
  }
  final solver = KinsolSolver(
    size: initialGuess.length,
    system: system,
    strategy: strategy,
    linearSolver: linearSolver,
    denseJac: denseJac,
    bandJac: bandJac,
    funcNormTol: funcNormTol,
    scaledStepTol: scaledStepTol,
    maxIterations: maxIterations,
    andersonDepth: andersonDepth,
    damping: damping,
    constraints: constraints,
    context: context,
  );
  try {
    return solver.solve(initialGuess, uScale: uScale, fScale: fScale);
  } finally {
    solver.dispose();
  }
}
