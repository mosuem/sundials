// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

import 'bindings/sundials_bindings.g.dart' as raw;
import 'context.dart';
import 'cvode.dart';
import 'exceptions.dart';
import 'linear_solver.dart';
import 'matrix.dart';
import 'vector.dart';

/// Time-integration mode for [ArkodeSolver].
enum ArkodeMode {
  /// Explicit Runge-Kutta (`ERKStepCreate`), requires `fExplicit`.
  explicit,

  /// Diagonally Implicit Runge-Kutta (`ARKStepCreate(null, fi)`), requires
  /// `fImplicit`.
  implicit,

  /// Implicit-Explicit Additive Runge-Kutta (`ARKStepCreate(fe, fi)`),
  /// requires both `fExplicit` and `fImplicit`.
  imex,
}

/// Cumulative runtime statistics reported by [ArkodeSolver.getStats].
@immutable
final class ArkodeStats {
  /// Creates an immutable snapshot of ARKODE statistics.
  const ArkodeStats({
    required this.numSteps,
    required this.numExpSteps,
    required this.numAccSteps,
    required this.numStepAttempts,
    required this.numFeEvals,
    required this.numFiEvals,
    required this.numLinSolvSetups,
    required this.numErrTestFails,
    required this.numNonlinSolvIters,
    required this.numRootEvals,
    required this.lastStep,
  });

  /// Total number of internal integration steps taken.
  final int numSteps;

  /// Number of explicit stability-limited steps.
  final int numExpSteps;

  /// Number of accuracy-limited steps.
  final int numAccSteps;

  /// Total number of attempted steps.
  final int numStepAttempts;

  /// Total number of explicit RHS evaluations (`fe`).
  final int numFeEvals;

  /// Total number of implicit RHS evaluations (`fi`).
  final int numFiEvals;

  /// Total number of linear solver setup calls (`0` for explicit mode).
  final int numLinSolvSetups;

  /// Total number of local error test failures.
  final int numErrTestFails;

  /// Total number of nonlinear solver iterations (`0` for explicit mode).
  final int numNonlinSolvIters;

  /// Total number of root function evaluations.
  final int numRootEvals;

  /// Step size used on the last internal step.
  final double lastStep;

  @override
  String toString() =>
      'ArkodeStats(steps: $numSteps, expSteps: $numExpSteps, '
      'accSteps: $numAccSteps, attempts: $numStepAttempts, '
      'feEvals: $numFeEvals, fiEvals: $numFiEvals, '
      'linSolvSetups: $numLinSolvSetups, errTestFails: $numErrTestFails, '
      'nonlinIters: $numNonlinSolvIters, rootEvals: $numRootEvals, '
      'lastStep: $lastStep)';
}

/// Trajectory, events, and statistics produced by [ArkodeSolver.integrate] or
/// [solveArkode].
@immutable
final class ArkodeSolution {
  /// Creates an immutable [ArkodeSolution].
  const ArkodeSolution({
    required this.t,
    required this.y,
    required this.events,
    required this.stats,
  });

  /// Output time points.
  final List<double> t;

  /// State vector snapshots corresponding to [t].
  final List<Float64List> y;

  /// Rootfinding events encountered during integration.
  final List<OdeEvent> events;

  /// Final ARKODE solver statistics.
  final ArkodeStats stats;
}

typedef _NativeArkRhsFn =
    ffi.Int Function(
      raw.sunrealtype t,
      raw.N_Vector y,
      raw.N_Vector ydot,
      ffi.Pointer<ffi.Void> userData,
    );

typedef _NativeArkRootFn =
    ffi.Int Function(
      raw.sunrealtype t,
      raw.N_Vector y,
      ffi.Pointer<raw.sunrealtype> gout,
      ffi.Pointer<ffi.Void> userData,
    );

typedef _NativeArkJacFn =
    ffi.Int Function(
      raw.sunrealtype t,
      raw.N_Vector y,
      raw.N_Vector fy,
      raw.SUNMatrix jac,
      ffi.Pointer<ffi.Void> userData,
      raw.N_Vector tmp1,
      raw.N_Vector tmp2,
      raw.N_Vector tmp3,
    );

final class _ArkodeResources {
  _ArkodeResources({
    required this.context,
    required this.ownsContext,
    required this.memCell,
  });

  final SundialsContext context;
  final bool ownsContext;
  final ffi.Pointer<ffi.Pointer<ffi.Void>> memCell;

  raw.N_Vector yVec = ffi.nullptr;
  raw.SUNMatrix matrix = ffi.nullptr;
  raw.SUNLinearSolver linearSolver = ffi.nullptr;

  ffi.NativeCallable<_NativeArkRhsFn>? feCallable;
  ffi.NativeCallable<_NativeArkRhsFn>? fiCallable;
  ffi.NativeCallable<_NativeArkRootFn>? rootCallable;
  ffi.NativeCallable<_NativeArkJacFn>? jacCallable;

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
      raw.ARKodeFree(memCell);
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
    if (yVec != ffi.nullptr) {
      raw.N_VDestroy(yVec);
      yVec = ffi.nullptr;
    }
    feCallable?.close();
    feCallable = null;
    fiCallable?.close();
    fiCallable = null;
    rootCallable?.close();
    rootCallable = null;
    jacCallable?.close();
    jacCallable = null;
    if (ownsContext) {
      context.dispose();
    }
  }
}

/// High-level ARKODE Runge-Kutta ODE solver supporting explicit (`ERKStep`),
/// diagonally implicit (`ARKStep`), and implicit-explicit (`IMEX`) splitting.
final class ArkodeSolver implements ffi.Finalizable {
  /// Creates and initializes an [ArkodeSolver] at initial time [t0] and state
  /// [y0].
  factory ArkodeSolver({
    required double t0,
    required List<double> y0,
    required ArkodeMode mode,
    OdeRhsFn? fExplicit,
    OdeRhsFn? fImplicit,
    int? order,
    double rtol = 1e-6,
    double atol = 1e-9,
    List<double>? atolVector,
    LinearSolverConfig linearSolver = const DenseLinearSolver(),
    OdeDenseJacFn? denseJac,
    OdeBandJacFn? bandJac,
    int rootCount = 0,
    OdeRootFn? rootFn,
    int maxSteps = 500,
    double? initStep,
    double? minStep,
    double? maxStep,
    Float64List? constraints,
    SundialsContext? context,
  }) {
    if (!t0.isFinite) {
      throw ArgumentError.value(t0, 't0', 'Must be finite.');
    }
    if (y0.isEmpty) {
      throw ArgumentError.value(y0.length, 'y0', 'Must not be empty.');
    }
    final n = y0.length;

    switch (mode) {
      case ArkodeMode.explicit:
        if (fExplicit == null) {
          throw ArgumentError('ArkodeMode.explicit requires fExplicit.');
        }
        if (fImplicit != null) {
          throw ArgumentError('ArkodeMode.explicit does not accept fImplicit.');
        }
        if (denseJac != null || bandJac != null) {
          throw ArgumentError(
            'ArkodeMode.explicit does not use Jacobian callbacks.',
          );
        }
      case ArkodeMode.implicit:
        if (fImplicit == null) {
          throw ArgumentError('ArkodeMode.implicit requires fImplicit.');
        }
        if (fExplicit != null) {
          throw ArgumentError('ArkodeMode.implicit does not accept fExplicit.');
        }
      case ArkodeMode.imex:
        if (fExplicit == null || fImplicit == null) {
          throw ArgumentError(
            'ArkodeMode.imex requires both fExplicit and fImplicit.',
          );
        }
    }

    if (rtol < 0 || !rtol.isFinite) {
      throw ArgumentError.value(rtol, 'rtol', 'Must be finite and >= 0.');
    }
    if (atolVector == null && (atol < 0 || !atol.isFinite)) {
      throw ArgumentError.value(atol, 'atol', 'Must be finite and >= 0.');
    }
    if (atolVector != null) {
      if (atolVector.length != n) {
        throw ArgumentError.value(
          atolVector.length,
          'atolVector',
          'Expected length $n, got ${atolVector.length}.',
        );
      }
      for (var i = 0; i < n; i++) {
        if (atolVector[i] < 0 || !atolVector[i].isFinite) {
          throw ArgumentError.value(
            atolVector[i],
            'atolVector[$i]',
            'Must be finite and >= 0.',
          );
        }
      }
    }
    if (denseJac != null && bandJac != null) {
      throw ArgumentError('Cannot specify both denseJac and bandJac.');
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
    if (rootCount < 0) {
      throw ArgumentError.value(rootCount, 'rootCount', 'Must be >= 0.');
    }
    if (rootCount > 0 && rootFn == null) {
      throw ArgumentError('rootFn must be provided when rootCount > 0.');
    }
    if (rootCount == 0 && rootFn != null) {
      throw ArgumentError('rootCount must be > 0 when rootFn is provided.');
    }
    if (maxSteps <= 0) {
      throw ArgumentError.value(maxSteps, 'maxSteps', 'Must be positive.');
    }
    if (order != null && order <= 0) {
      throw ArgumentError.value(order, 'order', 'Must be positive.');
    }
    if (constraints != null && constraints.length != n) {
      throw ArgumentError.value(
        constraints.length,
        'constraints',
        'Expected length $n, got ${constraints.length}.',
      );
    }

    final ownsContext = context == null;
    final ctx = context ?? SundialsContext();
    final memCell = calloc<ffi.Pointer<ffi.Void>>();
    final resources = _ArkodeResources(
      context: ctx,
      ownsContext: ownsContext,
      memCell: memCell,
    );

    try {
      ctx.clearLastError();
      final yVec = raw.N_VNew_Serial(n, ctx.pointer);
      if (yVec == ffi.nullptr) {
        throw const SundialsException(
          solver: 'ARKODE',
          operation: 'N_VNew_Serial',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to allocate ARKODE state vector.',
        );
      }
      resources.yVec = yVec;
      raw.N_VGetArrayPointer(yVec).asTypedList(n).setAll(0, y0);

      ffi.NativeCallable<_NativeArkRhsFn> wrapRhs(OdeRhsFn fn) =>
          ffi.NativeCallable<_NativeArkRhsFn>.isolateLocal((
            double t,
            raw.N_Vector y,
            raw.N_Vector ydot,
            ffi.Pointer<ffi.Void> userData,
          ) {
            try {
              final yView = raw.N_VGetArrayPointer(y).asTypedList(n);
              final ydotView = raw.N_VGetArrayPointer(ydot).asTypedList(n);
              fn(t, yView, ydotView);
              return 0;
            } catch (error, stackTrace) {
              resources.pendingError = error;
              resources.pendingStackTrace = stackTrace;
              return -1;
            }
          }, exceptionalReturn: -1);

      if (fExplicit != null) {
        resources.feCallable = wrapRhs(fExplicit);
      }
      if (fImplicit != null) {
        resources.fiCallable = wrapRhs(fImplicit);
      }

      final ffi.Pointer<ffi.Void> mem;
      final String createOp;
      switch (mode) {
        case ArkodeMode.explicit:
          createOp = 'ERKStepCreate';
          mem = raw.ERKStepCreate(
            resources.feCallable!.nativeFunction,
            t0,
            yVec,
            ctx.pointer,
          );
        case ArkodeMode.implicit:
          createOp = 'ARKStepCreate';
          mem = raw.ARKStepCreate(
            ffi.nullptr,
            resources.fiCallable!.nativeFunction,
            t0,
            yVec,
            ctx.pointer,
          );
        case ArkodeMode.imex:
          createOp = 'ARKStepCreate';
          mem = raw.ARKStepCreate(
            resources.feCallable!.nativeFunction,
            resources.fiCallable!.nativeFunction,
            t0,
            yVec,
            ctx.pointer,
          );
      }
      if (mem == ffi.nullptr) {
        throw SundialsException(
          solver: 'ARKODE',
          operation: createOp,
          code: raw.ARK_MEM_FAIL,
          message: 'Failed to create ARKODE stepper.',
          detail: ctx.lastErrorMessage,
        );
      }
      memCell.value = mem;

      if (order != null) {
        checkSundialsCode(
          raw.ARKodeSetOrder(mem, order),
          solver: 'ARKODE',
          operation: 'ARKodeSetOrder',
          detail: ctx.lastErrorMessage,
        );
      }

      if (atolVector != null) {
        final atolVec = SundialsVector.fromList(atolVector, context: ctx);
        try {
          checkSundialsCode(
            raw.ARKodeSVtolerances(mem, rtol, atolVec.pointer),
            solver: 'ARKODE',
            operation: 'ARKodeSVtolerances',
            detail: ctx.lastErrorMessage,
          );
        } finally {
          atolVec.dispose();
        }
      } else {
        checkSundialsCode(
          raw.ARKodeSStolerances(mem, rtol, atol),
          solver: 'ARKODE',
          operation: 'ARKodeSStolerances',
          detail: ctx.lastErrorMessage,
        );
      }

      if (mode != ArkodeMode.explicit) {
        final lsPair = createNativeLinearSolver(
          config: linearSolver,
          size: n,
          template: yVec,
          context: ctx,
        );
        resources.matrix = lsPair.matrix;
        resources.linearSolver = lsPair.solver;

        checkSundialsCode(
          raw.ARKodeSetLinearSolver(mem, lsPair.solver, lsPair.matrix),
          solver: 'ARKODE',
          operation: 'ARKodeSetLinearSolver',
          detail: ctx.lastErrorMessage,
        );

        if (denseJac != null) {
          final jacCallable = ffi.NativeCallable<_NativeArkJacFn>.isolateLocal((
            double t,
            raw.N_Vector y,
            raw.N_Vector fy,
            raw.SUNMatrix jac,
            ffi.Pointer<ffi.Void> userData,
            raw.N_Vector tmp1,
            raw.N_Vector tmp2,
            raw.N_Vector tmp3,
          ) {
            try {
              final yView = raw.N_VGetArrayPointer(y).asTypedList(n);
              final fyView = raw.N_VGetArrayPointer(fy).asTypedList(n);
              final jacView = DenseJacobianView.fromPointer(jac);
              denseJac(t, yView, fyView, jacView);
              return 0;
            } catch (error, stackTrace) {
              resources.pendingError = error;
              resources.pendingStackTrace = stackTrace;
              return -1;
            }
          }, exceptionalReturn: -1);
          resources.jacCallable = jacCallable;
          checkSundialsCode(
            raw.ARKodeSetJacFn(mem, jacCallable.nativeFunction),
            solver: 'ARKODE',
            operation: 'ARKodeSetJacFn',
            detail: ctx.lastErrorMessage,
          );
        } else if (bandJac != null) {
          final jacCallable = ffi.NativeCallable<_NativeArkJacFn>.isolateLocal((
            double t,
            raw.N_Vector y,
            raw.N_Vector fy,
            raw.SUNMatrix jac,
            ffi.Pointer<ffi.Void> userData,
            raw.N_Vector tmp1,
            raw.N_Vector tmp2,
            raw.N_Vector tmp3,
          ) {
            try {
              final yView = raw.N_VGetArrayPointer(y).asTypedList(n);
              final fyView = raw.N_VGetArrayPointer(fy).asTypedList(n);
              final jacView = BandJacobianView.fromPointer(jac);
              bandJac(t, yView, fyView, jacView);
              return 0;
            } catch (error, stackTrace) {
              resources.pendingError = error;
              resources.pendingStackTrace = stackTrace;
              return -1;
            }
          }, exceptionalReturn: -1);
          resources.jacCallable = jacCallable;
          checkSundialsCode(
            raw.ARKodeSetJacFn(mem, jacCallable.nativeFunction),
            solver: 'ARKODE',
            operation: 'ARKodeSetJacFn',
            detail: ctx.lastErrorMessage,
          );
        }
      }

      if (rootCount > 0 && rootFn != null) {
        final rootCallable = ffi.NativeCallable<_NativeArkRootFn>.isolateLocal((
          double t,
          raw.N_Vector y,
          ffi.Pointer<raw.sunrealtype> gout,
          ffi.Pointer<ffi.Void> userData,
        ) {
          try {
            final yView = raw.N_VGetArrayPointer(y).asTypedList(n);
            final goutView = gout.asTypedList(rootCount);
            rootFn(t, yView, goutView);
            return 0;
          } catch (error, stackTrace) {
            resources.pendingError = error;
            resources.pendingStackTrace = stackTrace;
            return -1;
          }
        }, exceptionalReturn: -1);
        resources.rootCallable = rootCallable;
        checkSundialsCode(
          raw.ARKodeRootInit(mem, rootCount, rootCallable.nativeFunction),
          solver: 'ARKODE',
          operation: 'ARKodeRootInit',
          detail: ctx.lastErrorMessage,
        );
      }

      checkSundialsCode(
        raw.ARKodeSetMaxNumSteps(mem, maxSteps),
        solver: 'ARKODE',
        operation: 'ARKodeSetMaxNumSteps',
        detail: ctx.lastErrorMessage,
      );
      if (initStep != null) {
        checkSundialsCode(
          raw.ARKodeSetInitStep(mem, initStep),
          solver: 'ARKODE',
          operation: 'ARKodeSetInitStep',
          detail: ctx.lastErrorMessage,
        );
      }
      if (minStep != null) {
        checkSundialsCode(
          raw.ARKodeSetMinStep(mem, minStep),
          solver: 'ARKODE',
          operation: 'ARKodeSetMinStep',
          detail: ctx.lastErrorMessage,
        );
      }
      if (maxStep != null) {
        checkSundialsCode(
          raw.ARKodeSetMaxStep(mem, maxStep),
          solver: 'ARKODE',
          operation: 'ARKodeSetMaxStep',
          detail: ctx.lastErrorMessage,
        );
      }
      if (constraints != null) {
        final cVec = SundialsVector.fromList(constraints, context: ctx);
        try {
          checkSundialsCode(
            raw.ARKodeSetConstraints(mem, cVec.pointer),
            solver: 'ARKODE',
            operation: 'ARKodeSetConstraints',
            detail: ctx.lastErrorMessage,
          );
        } finally {
          cVec.dispose();
        }
      }

      return ArkodeSolver._(
        resources,
        mode: mode,
        length: n,
        rootCount: rootCount,
        currentT: t0,
      );
    } catch (_) {
      resources.dispose();
      rethrow;
    }
  }

  ArkodeSolver._(
    this._resources, {
    required this.mode,
    required int length,
    required int rootCount,
    required double currentT,
  }) : _length = length,
       _rootCount = rootCount,
       _currentT = currentT {
    _finalizer.attach(this, _resources, detach: this);
  }

  static final Finalizer<_ArkodeResources> _finalizer =
      Finalizer<_ArkodeResources>((resources) => resources.dispose());

  final _ArkodeResources _resources;

  /// Integration splitting mode of this solver.
  final ArkodeMode mode;

  final int _length;
  final int _rootCount;
  double _currentT;

  /// Number of state variables in the ODE system.
  int get length => _length;

  /// Current integration time.
  double get currentT => _currentT;

  /// Whether [dispose] has been called on this solver.
  bool get isDisposed => _resources.disposed;

  /// Advances the ODE solution toward [tOut] using `ARK_NORMAL`.
  ///
  /// If a root is found before [tOut], returns the time and state at the root
  /// with a non-null `rootsFound` list; otherwise `rootsFound` is `null`.
  ({double t, Float64List y, List<int>? rootsFound}) step(double tOut) {
    _ensureNotDisposed();
    if (!tOut.isFinite) {
      throw ArgumentError.value(tOut, 'tOut', 'Must be finite.');
    }
    return using((arena) {
      _resources.context.clearLastError();
      _resources.clearPendingError();
      final tRetPtr = arena<raw.sunrealtype>();
      final mem = _resources.memCell.value;
      final rc = raw.ARKodeEvolve(
        mem,
        tOut,
        _resources.yVec,
        tRetPtr,
        raw.ARK_NORMAL,
      );
      keepAlive(this);
      _resources.rethrowPendingErrorIfAny();

      if (rc == raw.ARK_ROOT_RETURN) {
        final rootsPtr = arena<ffi.Int>(_rootCount);
        final rootRc = raw.ARKodeGetRootInfo(mem, rootsPtr);
        keepAlive(this);
        checkSundialsCode(
          rootRc,
          solver: 'ARKODE',
          operation: 'ARKodeGetRootInfo',
          detail: _resources.context.lastErrorMessage,
        );
        final roots = List<int>.generate(_rootCount, (i) => rootsPtr[i]);
        _currentT = tRetPtr.value;
        return (t: _currentT, y: _copyCurrentY(), rootsFound: roots);
      }

      if (rc != raw.ARK_SUCCESS && rc != raw.ARK_TSTOP_RETURN) {
        checkSundialsCode(
          rc,
          solver: 'ARKODE',
          operation: 'ARKodeEvolve',
          detail: _resources.context.lastErrorMessage,
        );
      }

      _currentT = tRetPtr.value;
      return (t: _currentT, y: _copyCurrentY(), rootsFound: null);
    });
  }

  /// Integrates the ODE across strictly monotonic output times [tEval]
  /// (forward or backward from [currentT]).
  ArkodeSolution integrate(List<double> tEval, {bool stopOnRoot = false}) {
    _ensureNotDisposed();
    validateMonotonicTEval(tEval, _currentT);

    final tOut = <double>[];
    final yOut = <Float64List>[];
    final events = <OdeEvent>[];

    var stopped = false;
    for (final tTarget in tEval) {
      if (tTarget == _currentT) {
        tOut.add(_currentT);
        yOut.add(_copyCurrentY());
        continue;
      }

      while (true) {
        final result = step(tTarget);
        final roots = result.rootsFound;
        if (roots != null) {
          events.add(OdeEvent(t: result.t, y: result.y, rootsFound: roots));
          if (stopOnRoot) {
            tOut.add(result.t);
            yOut.add(result.y);
            stopped = true;
            break;
          }
          if (result.t == tTarget) {
            tOut.add(result.t);
            yOut.add(result.y);
            break;
          }
          continue;
        }
        tOut.add(result.t);
        yOut.add(result.y);
        break;
      }

      if (stopped) {
        break;
      }
    }

    return ArkodeSolution(t: tOut, y: yOut, events: events, stats: getStats());
  }

  /// Reinitializes the solver with a new initial time [t0] and state [y0].
  void reInit(double t0, List<double> y0) {
    _ensureNotDisposed();
    if (!t0.isFinite) {
      throw ArgumentError.value(t0, 't0', 'Must be finite.');
    }
    if (y0.length != _length) {
      throw ArgumentError.value(
        y0.length,
        'y0',
        'Expected length $_length, got ${y0.length}.',
      );
    }
    _resources.context.clearLastError();
    raw.N_VGetArrayPointer(_resources.yVec).asTypedList(_length).setAll(0, y0);
    final mem = _resources.memCell.value;
    final int rc;
    final String op;
    switch (mode) {
      case ArkodeMode.explicit:
        op = 'ERKStepReInit';
        rc = raw.ERKStepReInit(
          mem,
          _resources.feCallable!.nativeFunction,
          t0,
          _resources.yVec,
        );
      case ArkodeMode.implicit:
        op = 'ARKStepReInit';
        rc = raw.ARKStepReInit(
          mem,
          ffi.nullptr,
          _resources.fiCallable!.nativeFunction,
          t0,
          _resources.yVec,
        );
      case ArkodeMode.imex:
        op = 'ARKStepReInit';
        rc = raw.ARKStepReInit(
          mem,
          _resources.feCallable!.nativeFunction,
          _resources.fiCallable!.nativeFunction,
          t0,
          _resources.yVec,
        );
    }
    keepAlive(this);
    checkSundialsCode(
      rc,
      solver: 'ARKODE',
      operation: op,
      detail: _resources.context.lastErrorMessage,
    );
    _currentT = t0;
  }

  /// Queries cumulative ARKODE solver statistics.
  ArkodeStats getStats() {
    _ensureNotDisposed();
    return using((arena) {
      final mem = _resources.memCell.value;
      final nSteps = arena<ffi.Long>();
      final nExpSteps = arena<ffi.Long>();
      final nAccSteps = arena<ffi.Long>();
      final nAttempts = arena<ffi.Long>();
      final nFe = arena<ffi.Long>();
      final nFi = arena<ffi.Long>();
      final nLinSetups = arena<ffi.Long>();
      final nErrFails = arena<ffi.Long>();
      final nNonlinIters = arena<ffi.Long>();
      final nRootEvals = arena<ffi.Long>();
      final lastStep = arena<raw.sunrealtype>();

      checkSundialsCode(
        raw.ARKodeGetNumSteps(mem, nSteps),
        solver: 'ARKODE',
        operation: 'ARKodeGetNumSteps',
      );
      checkSundialsCode(
        raw.ARKodeGetNumExpSteps(mem, nExpSteps),
        solver: 'ARKODE',
        operation: 'ARKodeGetNumExpSteps',
      );
      checkSundialsCode(
        raw.ARKodeGetNumAccSteps(mem, nAccSteps),
        solver: 'ARKODE',
        operation: 'ARKodeGetNumAccSteps',
      );
      checkSundialsCode(
        raw.ARKodeGetNumStepAttempts(mem, nAttempts),
        solver: 'ARKODE',
        operation: 'ARKodeGetNumStepAttempts',
      );
      checkSundialsCode(
        raw.ARKodeGetNumErrTestFails(mem, nErrFails),
        solver: 'ARKODE',
        operation: 'ARKodeGetNumErrTestFails',
      );
      checkSundialsCode(
        raw.ARKodeGetLastStep(mem, lastStep),
        solver: 'ARKODE',
        operation: 'ARKodeGetLastStep',
      );

      if (mode == ArkodeMode.explicit) {
        checkSundialsCode(
          raw.ARKodeGetNumRhsEvals(mem, 0, nFe),
          solver: 'ARKODE',
          operation: 'ARKodeGetNumRhsEvals',
        );
        nFi.value = 0;
        nLinSetups.value = 0;
        nNonlinIters.value = 0;
      } else {
        checkSundialsCode(
          raw.ARKodeGetNumRhsEvals(mem, 0, nFe),
          solver: 'ARKODE',
          operation: 'ARKodeGetNumRhsEvals',
        );
        checkSundialsCode(
          raw.ARKodeGetNumRhsEvals(mem, 1, nFi),
          solver: 'ARKODE',
          operation: 'ARKodeGetNumRhsEvals',
        );
        checkSundialsCode(
          raw.ARKodeGetNumLinSolvSetups(mem, nLinSetups),
          solver: 'ARKODE',
          operation: 'ARKodeGetNumLinSolvSetups',
        );
        checkSundialsCode(
          raw.ARKodeGetNumNonlinSolvIters(mem, nNonlinIters),
          solver: 'ARKODE',
          operation: 'ARKodeGetNumNonlinSolvIters',
        );
      }

      if (_rootCount > 0) {
        checkSundialsCode(
          raw.ARKodeGetNumGEvals(mem, nRootEvals),
          solver: 'ARKODE',
          operation: 'ARKodeGetNumGEvals',
        );
      } else {
        nRootEvals.value = 0;
      }

      keepAlive(this);

      return ArkodeStats(
        numSteps: nSteps.value,
        numExpSteps: nExpSteps.value,
        numAccSteps: nAccSteps.value,
        numStepAttempts: nAttempts.value,
        numFeEvals: nFe.value,
        numFiEvals: nFi.value,
        numLinSolvSetups: nLinSetups.value,
        numErrTestFails: nErrFails.value,
        numNonlinSolvIters: nNonlinIters.value,
        numRootEvals: nRootEvals.value,
        lastStep: lastStep.value,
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

  Float64List _copyCurrentY() {
    final copy = Float64List.fromList(
      raw.N_VGetArrayPointer(_resources.yVec).asTypedList(_length),
    );
    keepAlive(this);
    return copy;
  }

  void _ensureNotDisposed() {
    if (_resources.disposed) {
      throw StateError('ArkodeSolver has already been disposed.');
    }
  }
}

/// Convenience one-shot wrapper that creates an [ArkodeSolver], integrates
/// over [tEval], and disposes the solver before returning.
ArkodeSolution solveArkode({
  required double t0,
  required List<double> y0,
  required List<double> tEval,
  required ArkodeMode mode,
  OdeRhsFn? fExplicit,
  OdeRhsFn? fImplicit,
  int? order,
  double rtol = 1e-6,
  double atol = 1e-9,
  List<double>? atolVector,
  LinearSolverConfig linearSolver = const DenseLinearSolver(),
  OdeDenseJacFn? denseJac,
  OdeBandJacFn? bandJac,
  int rootCount = 0,
  OdeRootFn? rootFn,
  bool stopOnRoot = false,
  int maxSteps = 500,
  double? initStep,
  double? minStep,
  double? maxStep,
  Float64List? constraints,
  SundialsContext? context,
}) {
  final solver = ArkodeSolver(
    t0: t0,
    y0: y0,
    mode: mode,
    fExplicit: fExplicit,
    fImplicit: fImplicit,
    order: order,
    rtol: rtol,
    atol: atol,
    atolVector: atolVector,
    linearSolver: linearSolver,
    denseJac: denseJac,
    bandJac: bandJac,
    rootCount: rootCount,
    rootFn: rootFn,
    maxSteps: maxSteps,
    initStep: initStep,
    minStep: minStep,
    maxStep: maxStep,
    constraints: constraints,
    context: context,
  );
  try {
    return solver.integrate(tEval, stopOnRoot: stopOnRoot);
  } finally {
    solver.dispose();
  }
}
