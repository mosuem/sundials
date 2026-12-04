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

/// Residual callback $F(t, y, y') = 0$ for the IDA DAE solver.
///
/// Write the residual into [residual]. Do not retain any of the zero-copy
/// [Float64List] views past the end of the call.
typedef DaeResFn =
    void Function(
      double t,
      Float64List y,
      Float64List yp,
      Float64List residual,
    );

/// Rootfinding event callback $g(t, y, y') = 0$ for the IDA DAE solver.
typedef DaeRootFn =
    void Function(double t, Float64List y, Float64List yp, Float64List gout);

/// Analytical dense Jacobian callback
/// $J = \partial F / \partial y + c_j \, \partial F / \partial y'$.
typedef DaeDenseJacFn =
    void Function(
      double t,
      double cj,
      Float64List y,
      Float64List yp,
      Float64List residual,
      DenseJacobianView jac,
    );

/// Analytical banded Jacobian callback
/// $J = \partial F / \partial y + c_j \, \partial F / \partial y'$.
typedef DaeBandJacFn =
    void Function(
      double t,
      double cj,
      Float64List y,
      Float64List yp,
      Float64List residual,
      BandJacobianView jac,
    );

/// Cumulative runtime statistics reported by [IdaSolver.getStats].
@immutable
final class IdaStats {
  /// Creates an immutable snapshot of IDA statistics.
  const IdaStats({
    required this.numSteps,
    required this.numResEvals,
    required this.numLinSolvSetups,
    required this.numErrTestFails,
    required this.numNonlinSolvIters,
    required this.numRootEvals,
    required this.lastOrder,
    required this.lastStep,
  });

  /// Total number of internal BDF steps taken.
  final int numSteps;

  /// Total number of residual function evaluations.
  final int numResEvals;

  /// Total number of linear solver setup calls.
  final int numLinSolvSetups;

  /// Total number of local error test failures.
  final int numErrTestFails;

  /// Total number of nonlinear solver iterations.
  final int numNonlinSolvIters;

  /// Total number of root function evaluations.
  final int numRootEvals;

  /// BDF order used on the last internal step.
  final int lastOrder;

  /// Step size used on the last internal step.
  final double lastStep;

  @override
  String toString() =>
      'IdaStats(steps: $numSteps, resEvals: $numResEvals, '
      'linSolvSetups: $numLinSolvSetups, errTestFails: $numErrTestFails, '
      'nonlinIters: $numNonlinSolvIters, rootEvals: $numRootEvals, '
      'lastOrder: $lastOrder, lastStep: $lastStep)';
}

/// Rootfinding event recorded during DAE integration.
@immutable
final class DaeEvent {
  /// Creates an immutable [DaeEvent].
  const DaeEvent({
    required this.t,
    required this.y,
    required this.yp,
    required this.rootsFound,
  });

  /// Time at which one or more root functions crossed zero.
  final double t;

  /// Copy of the state vector $y(t)$.
  final Float64List y;

  /// Copy of the state derivative vector $y'(t)$.
  final Float64List yp;

  /// Root status flags (`+1`, `-1`, or `0`).
  final List<int> rootsFound;
}

/// Trajectory, events, and statistics produced by [IdaSolver.integrate] or
/// [solveDae].
@immutable
final class DaeSolution {
  /// Creates an immutable [DaeSolution].
  const DaeSolution({
    required this.t,
    required this.y,
    required this.yp,
    required this.events,
    required this.stats,
  });

  /// Output time points.
  final List<double> t;

  /// State vector snapshots $y(t)$ corresponding to [t].
  final List<Float64List> y;

  /// State derivative snapshots $y'(t)$ corresponding to [t].
  final List<Float64List> yp;

  /// Rootfinding events encountered during integration.
  final List<DaeEvent> events;

  /// Final IDA solver statistics.
  final IdaStats stats;
}

typedef _NativeIdaResFn =
    ffi.Int Function(
      raw.sunrealtype t,
      raw.N_Vector y,
      raw.N_Vector yp,
      raw.N_Vector r,
      ffi.Pointer<ffi.Void> userData,
    );

typedef _NativeIdaRootFn =
    ffi.Int Function(
      raw.sunrealtype t,
      raw.N_Vector y,
      raw.N_Vector yp,
      ffi.Pointer<raw.sunrealtype> gout,
      ffi.Pointer<ffi.Void> userData,
    );

typedef _NativeIdaJacFn =
    ffi.Int Function(
      raw.sunrealtype t,
      raw.sunrealtype cj,
      raw.N_Vector y,
      raw.N_Vector yp,
      raw.N_Vector r,
      raw.SUNMatrix jac,
      ffi.Pointer<ffi.Void> userData,
      raw.N_Vector tmp1,
      raw.N_Vector tmp2,
      raw.N_Vector tmp3,
    );

final class _IdaResources {
  _IdaResources({
    required this.context,
    required this.ownsContext,
    required this.memCell,
  });

  final SundialsContext context;
  final bool ownsContext;
  final ffi.Pointer<ffi.Pointer<ffi.Void>> memCell;

  raw.N_Vector yVec = ffi.nullptr;
  raw.N_Vector ypVec = ffi.nullptr;
  raw.SUNMatrix matrix = ffi.nullptr;
  raw.SUNLinearSolver linearSolver = ffi.nullptr;

  ffi.NativeCallable<_NativeIdaResFn>? resCallable;
  ffi.NativeCallable<_NativeIdaRootFn>? rootCallable;
  ffi.NativeCallable<_NativeIdaJacFn>? jacCallable;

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
      raw.IDAFree(memCell);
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
    if (ypVec != ffi.nullptr) {
      raw.N_VDestroy(ypVec);
      ypVec = ffi.nullptr;
    }
    if (yVec != ffi.nullptr) {
      raw.N_VDestroy(yVec);
      yVec = ffi.nullptr;
    }
    resCallable?.close();
    resCallable = null;
    rootCallable?.close();
    rootCallable = null;
    jacCallable?.close();
    jacCallable = null;
    if (ownsContext) {
      context.dispose();
    }
  }
}

/// High-level IDA/IDAS Differential-Algebraic Equation (DAE) solver for
/// implicit systems $F(t, y, y') = 0$.
final class IdaSolver implements ffi.Finalizable {
  /// Creates and initializes an [IdaSolver] at initial time [t0], state [y0],
  /// and derivative [yp0].
  ///
  /// When [variableIds] is provided, each entry must be `1.0` (differential
  /// variable) or `0.0` (algebraic variable). This is required before calling
  /// [calcIc] with `computeAllY: false` (`IDA_YA_YDP_INIT`) or setting
  /// [suppressAlgebraicError] to `true`.
  factory IdaSolver({
    required double t0,
    required List<double> y0,
    required List<double> yp0,
    required DaeResFn residual,
    double rtol = 1e-6,
    double atol = 1e-9,
    List<double>? atolVector,
    LinearSolverConfig linearSolver = const DenseLinearSolver(),
    DaeDenseJacFn? denseJac,
    DaeBandJacFn? bandJac,
    int rootCount = 0,
    DaeRootFn? rootFn,
    Float64List? variableIds,
    bool suppressAlgebraicError = false,
    Float64List? constraints,
    int maxSteps = 500,
    int? maxOrder,
    double? initStep,
    double? maxStep,
    SundialsContext? context,
  }) {
    if (!t0.isFinite) {
      throw ArgumentError.value(t0, 't0', 'Must be finite.');
    }
    if (y0.isEmpty) {
      throw ArgumentError.value(y0.length, 'y0', 'Must not be empty.');
    }
    final n = y0.length;
    if (yp0.length != n) {
      throw ArgumentError.value(
        yp0.length,
        'yp0',
        'Expected length $n, got ${yp0.length}.',
      );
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
    if (variableIds != null && variableIds.length != n) {
      throw ArgumentError.value(
        variableIds.length,
        'variableIds',
        'Expected length $n, got ${variableIds.length}.',
      );
    }
    if (constraints != null && constraints.length != n) {
      throw ArgumentError.value(
        constraints.length,
        'constraints',
        'Expected length $n, got ${constraints.length}.',
      );
    }
    if (maxSteps <= 0) {
      throw ArgumentError.value(maxSteps, 'maxSteps', 'Must be positive.');
    }
    if (maxOrder != null && maxOrder <= 0) {
      throw ArgumentError.value(maxOrder, 'maxOrder', 'Must be positive.');
    }

    final ownsContext = context == null;
    final ctx = context ?? SundialsContext();
    final memCell = calloc<ffi.Pointer<ffi.Void>>();
    final resources = _IdaResources(
      context: ctx,
      ownsContext: ownsContext,
      memCell: memCell,
    );

    try {
      ctx.clearLastError();
      final yVec = raw.N_VNew_Serial(n, ctx.pointer);
      if (yVec == ffi.nullptr) {
        throw const SundialsException(
          solver: 'IDA',
          operation: 'N_VNew_Serial',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to allocate IDA state vector.',
        );
      }
      resources.yVec = yVec;
      raw.N_VGetArrayPointer(yVec).asTypedList(n).setAll(0, y0);

      final ypVec = raw.N_VNew_Serial(n, ctx.pointer);
      if (ypVec == ffi.nullptr) {
        throw const SundialsException(
          solver: 'IDA',
          operation: 'N_VNew_Serial',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to allocate IDA derivative vector.',
        );
      }
      resources.ypVec = ypVec;
      raw.N_VGetArrayPointer(ypVec).asTypedList(n).setAll(0, yp0);

      final mem = raw.IDACreate(ctx.pointer);
      if (mem == ffi.nullptr) {
        throw SundialsException(
          solver: 'IDA',
          operation: 'IDACreate',
          code: raw.IDA_MEM_FAIL,
          message: 'Failed to allocate IDA memory.',
          detail: ctx.lastErrorMessage,
        );
      }
      memCell.value = mem;

      final resCallable = ffi.NativeCallable<_NativeIdaResFn>.isolateLocal((
        double t,
        raw.N_Vector y,
        raw.N_Vector yp,
        raw.N_Vector r,
        ffi.Pointer<ffi.Void> userData,
      ) {
        try {
          final yView = raw.N_VGetArrayPointer(y).asTypedList(n);
          final ypView = raw.N_VGetArrayPointer(yp).asTypedList(n);
          final rView = raw.N_VGetArrayPointer(r).asTypedList(n);
          residual(t, yView, ypView, rView);
          return 0;
        } catch (error, stackTrace) {
          resources.pendingError = error;
          resources.pendingStackTrace = stackTrace;
          return -1;
        }
      }, exceptionalReturn: -1);
      resources.resCallable = resCallable;

      checkSundialsCode(
        raw.IDAInit(mem, resCallable.nativeFunction, t0, yVec, ypVec),
        solver: 'IDA',
        operation: 'IDAInit',
        detail: ctx.lastErrorMessage,
      );

      if (atolVector != null) {
        final atolVec = SundialsVector.fromList(atolVector, context: ctx);
        try {
          checkSundialsCode(
            raw.IDASVtolerances(mem, rtol, atolVec.pointer),
            solver: 'IDA',
            operation: 'IDASVtolerances',
            detail: ctx.lastErrorMessage,
          );
        } finally {
          atolVec.dispose();
        }
      } else {
        checkSundialsCode(
          raw.IDASStolerances(mem, rtol, atol),
          solver: 'IDA',
          operation: 'IDASStolerances',
          detail: ctx.lastErrorMessage,
        );
      }

      final lsPair = createNativeLinearSolver(
        config: linearSolver,
        size: n,
        template: yVec,
        context: ctx,
      );
      resources.matrix = lsPair.matrix;
      resources.linearSolver = lsPair.solver;

      checkSundialsCode(
        raw.IDASetLinearSolver(mem, lsPair.solver, lsPair.matrix),
        solver: 'IDA',
        operation: 'IDASetLinearSolver',
        detail: ctx.lastErrorMessage,
      );

      if (denseJac != null) {
        final jacCallable = ffi.NativeCallable<_NativeIdaJacFn>.isolateLocal((
          double t,
          double cj,
          raw.N_Vector y,
          raw.N_Vector yp,
          raw.N_Vector r,
          raw.SUNMatrix jac,
          ffi.Pointer<ffi.Void> userData,
          raw.N_Vector tmp1,
          raw.N_Vector tmp2,
          raw.N_Vector tmp3,
        ) {
          try {
            final yView = raw.N_VGetArrayPointer(y).asTypedList(n);
            final ypView = raw.N_VGetArrayPointer(yp).asTypedList(n);
            final rView = raw.N_VGetArrayPointer(r).asTypedList(n);
            final jacView = DenseJacobianView.fromPointer(jac);
            denseJac(t, cj, yView, ypView, rView, jacView);
            return 0;
          } catch (error, stackTrace) {
            resources.pendingError = error;
            resources.pendingStackTrace = stackTrace;
            return -1;
          }
        }, exceptionalReturn: -1);
        resources.jacCallable = jacCallable;
        checkSundialsCode(
          raw.IDASetJacFn(mem, jacCallable.nativeFunction),
          solver: 'IDA',
          operation: 'IDASetJacFn',
          detail: ctx.lastErrorMessage,
        );
      } else if (bandJac != null) {
        final jacCallable = ffi.NativeCallable<_NativeIdaJacFn>.isolateLocal((
          double t,
          double cj,
          raw.N_Vector y,
          raw.N_Vector yp,
          raw.N_Vector r,
          raw.SUNMatrix jac,
          ffi.Pointer<ffi.Void> userData,
          raw.N_Vector tmp1,
          raw.N_Vector tmp2,
          raw.N_Vector tmp3,
        ) {
          try {
            final yView = raw.N_VGetArrayPointer(y).asTypedList(n);
            final ypView = raw.N_VGetArrayPointer(yp).asTypedList(n);
            final rView = raw.N_VGetArrayPointer(r).asTypedList(n);
            final jacView = BandJacobianView.fromPointer(jac);
            bandJac(t, cj, yView, ypView, rView, jacView);
            return 0;
          } catch (error, stackTrace) {
            resources.pendingError = error;
            resources.pendingStackTrace = stackTrace;
            return -1;
          }
        }, exceptionalReturn: -1);
        resources.jacCallable = jacCallable;
        checkSundialsCode(
          raw.IDASetJacFn(mem, jacCallable.nativeFunction),
          solver: 'IDA',
          operation: 'IDASetJacFn',
          detail: ctx.lastErrorMessage,
        );
      }

      if (rootCount > 0 && rootFn != null) {
        final rootCallable = ffi.NativeCallable<_NativeIdaRootFn>.isolateLocal((
          double t,
          raw.N_Vector y,
          raw.N_Vector yp,
          ffi.Pointer<raw.sunrealtype> gout,
          ffi.Pointer<ffi.Void> userData,
        ) {
          try {
            final yView = raw.N_VGetArrayPointer(y).asTypedList(n);
            final ypView = raw.N_VGetArrayPointer(yp).asTypedList(n);
            final goutView = gout.asTypedList(rootCount);
            rootFn(t, yView, ypView, goutView);
            return 0;
          } catch (error, stackTrace) {
            resources.pendingError = error;
            resources.pendingStackTrace = stackTrace;
            return -1;
          }
        }, exceptionalReturn: -1);
        resources.rootCallable = rootCallable;
        checkSundialsCode(
          raw.IDARootInit(mem, rootCount, rootCallable.nativeFunction),
          solver: 'IDA',
          operation: 'IDARootInit',
          detail: ctx.lastErrorMessage,
        );
      }

      if (variableIds != null) {
        final idVec = SundialsVector.fromList(variableIds, context: ctx);
        try {
          checkSundialsCode(
            raw.IDASetId(mem, idVec.pointer),
            solver: 'IDA',
            operation: 'IDASetId',
            detail: ctx.lastErrorMessage,
          );
        } finally {
          idVec.dispose();
        }
      }

      if (suppressAlgebraicError) {
        checkSundialsCode(
          raw.IDASetSuppressAlg(mem, 1),
          solver: 'IDA',
          operation: 'IDASetSuppressAlg',
          detail: ctx.lastErrorMessage,
        );
      }

      if (constraints != null) {
        final cVec = SundialsVector.fromList(constraints, context: ctx);
        try {
          checkSundialsCode(
            raw.IDASetConstraints(mem, cVec.pointer),
            solver: 'IDA',
            operation: 'IDASetConstraints',
            detail: ctx.lastErrorMessage,
          );
        } finally {
          cVec.dispose();
        }
      }

      checkSundialsCode(
        raw.IDASetMaxNumSteps(mem, maxSteps),
        solver: 'IDA',
        operation: 'IDASetMaxNumSteps',
        detail: ctx.lastErrorMessage,
      );
      if (maxOrder != null) {
        checkSundialsCode(
          raw.IDASetMaxOrd(mem, maxOrder),
          solver: 'IDA',
          operation: 'IDASetMaxOrd',
          detail: ctx.lastErrorMessage,
        );
      }
      if (initStep != null) {
        checkSundialsCode(
          raw.IDASetInitStep(mem, initStep),
          solver: 'IDA',
          operation: 'IDASetInitStep',
          detail: ctx.lastErrorMessage,
        );
      }
      if (maxStep != null) {
        checkSundialsCode(
          raw.IDASetMaxStep(mem, maxStep),
          solver: 'IDA',
          operation: 'IDASetMaxStep',
          detail: ctx.lastErrorMessage,
        );
      }

      return IdaSolver._(
        resources,
        length: n,
        rootCount: rootCount,
        currentT: t0,
      );
    } catch (_) {
      resources.dispose();
      rethrow;
    }
  }

  IdaSolver._(
    this._resources, {
    required int length,
    required int rootCount,
    required double currentT,
  }) : _length = length,
       _rootCount = rootCount,
       _currentT = currentT {
    _finalizer.attach(this, _resources, detach: this);
  }

  static final Finalizer<_IdaResources> _finalizer = Finalizer<_IdaResources>(
    (resources) => resources.dispose(),
  );

  final _IdaResources _resources;
  final int _length;
  final int _rootCount;
  double _currentT;

  /// Number of state variables in the DAE system.
  int get length => _length;

  /// Current integration time.
  double get currentT => _currentT;

  /// Whether [dispose] has been called on this solver.
  bool get isDisposed => _resources.disposed;

  /// Computes consistent initial conditions `(y, yp)` using `IDACalcIC` and
  /// updates the solver's internal state with `IDAGetConsistentIC`.
  ///
  /// When [computeAllY] is `false` (default), uses `IDA_YA_YDP_INIT` (computes
  /// algebraic components of `y` and differential components of `yp`; requires
  /// `variableIds`). When `true`, uses `IDA_Y_INIT` (computes all of `y` given
  /// `yp`). [tOut1] indicates the first output time to determine integration
  /// direction and scaling.
  ({Float64List y, Float64List yp}) calcIc({
    required double tOut1,
    bool computeAllY = false,
  }) {
    _ensureNotDisposed();
    if (!tOut1.isFinite) {
      throw ArgumentError.value(tOut1, 'tOut1', 'Must be finite.');
    }
    _resources.context.clearLastError();
    _resources.clearPendingError();
    final mem = _resources.memCell.value;
    final icOpt = computeAllY ? raw.IDA_Y_INIT : raw.IDA_YA_YDP_INIT;
    final rc = raw.IDACalcIC(mem, icOpt, tOut1);
    keepAlive(this);
    _resources.rethrowPendingErrorIfAny();
    checkSundialsCode(
      rc,
      solver: 'IDA',
      operation: 'IDACalcIC',
      detail: _resources.context.lastErrorMessage,
    );

    final getRc = raw.IDAGetConsistentIC(
      mem,
      _resources.yVec,
      _resources.ypVec,
    );
    keepAlive(this);
    checkSundialsCode(
      getRc,
      solver: 'IDA',
      operation: 'IDAGetConsistentIC',
      detail: _resources.context.lastErrorMessage,
    );

    return (y: _copyCurrentY(), yp: _copyCurrentYp());
  }

  /// Advances the DAE solution toward [tOut] using `IDA_NORMAL`.
  ({double t, Float64List y, Float64List yp, List<int>? rootsFound}) step(
    double tOut,
  ) {
    _ensureNotDisposed();
    if (!tOut.isFinite) {
      throw ArgumentError.value(tOut, 'tOut', 'Must be finite.');
    }
    return using((arena) {
      _resources.context.clearLastError();
      _resources.clearPendingError();
      final tRetPtr = arena<raw.sunrealtype>();
      final mem = _resources.memCell.value;
      final rc = raw.IDASolve(
        mem,
        tOut,
        tRetPtr,
        _resources.yVec,
        _resources.ypVec,
        raw.IDA_NORMAL,
      );
      keepAlive(this);
      _resources.rethrowPendingErrorIfAny();

      if (rc == raw.IDA_ROOT_RETURN) {
        final rootsPtr = arena<ffi.Int>(_rootCount);
        final rootRc = raw.IDAGetRootInfo(mem, rootsPtr);
        keepAlive(this);
        checkSundialsCode(
          rootRc,
          solver: 'IDA',
          operation: 'IDAGetRootInfo',
          detail: _resources.context.lastErrorMessage,
        );
        final roots = List<int>.generate(_rootCount, (i) => rootsPtr[i]);
        _currentT = tRetPtr.value;
        return (
          t: _currentT,
          y: _copyCurrentY(),
          yp: _copyCurrentYp(),
          rootsFound: roots,
        );
      }

      if (rc != raw.IDA_SUCCESS && rc != raw.IDA_TSTOP_RETURN) {
        checkSundialsCode(
          rc,
          solver: 'IDA',
          operation: 'IDASolve',
          detail: _resources.context.lastErrorMessage,
        );
      }

      _currentT = tRetPtr.value;
      return (
        t: _currentT,
        y: _copyCurrentY(),
        yp: _copyCurrentYp(),
        rootsFound: null,
      );
    });
  }

  /// Integrates the DAE across strictly monotonic output times [tEval]
  /// (forward or backward from [currentT]).
  DaeSolution integrate(List<double> tEval, {bool stopOnRoot = false}) {
    _ensureNotDisposed();
    validateMonotonicTEval(tEval, _currentT);

    final tOut = <double>[];
    final yOut = <Float64List>[];
    final ypOut = <Float64List>[];
    final events = <DaeEvent>[];

    var stopped = false;
    for (final tTarget in tEval) {
      if (tTarget == _currentT) {
        tOut.add(_currentT);
        yOut.add(_copyCurrentY());
        ypOut.add(_copyCurrentYp());
        continue;
      }

      while (true) {
        final result = step(tTarget);
        final roots = result.rootsFound;
        if (roots != null) {
          events.add(
            DaeEvent(
              t: result.t,
              y: result.y,
              yp: result.yp,
              rootsFound: roots,
            ),
          );
          if (stopOnRoot) {
            tOut.add(result.t);
            yOut.add(result.y);
            ypOut.add(result.yp);
            stopped = true;
            break;
          }
          if (result.t == tTarget) {
            tOut.add(result.t);
            yOut.add(result.y);
            ypOut.add(result.yp);
            break;
          }
          continue;
        }
        tOut.add(result.t);
        yOut.add(result.y);
        ypOut.add(result.yp);
        break;
      }

      if (stopped) {
        break;
      }
    }

    return DaeSolution(
      t: tOut,
      y: yOut,
      yp: ypOut,
      events: events,
      stats: getStats(),
    );
  }

  /// Reinitializes the DAE solver at new initial conditions `(t0, y0, yp0)`.
  void reInit(double t0, List<double> y0, List<double> yp0) {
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
    if (yp0.length != _length) {
      throw ArgumentError.value(
        yp0.length,
        'yp0',
        'Expected length $_length, got ${yp0.length}.',
      );
    }
    _resources.context.clearLastError();
    raw.N_VGetArrayPointer(_resources.yVec).asTypedList(_length).setAll(0, y0);
    raw.N_VGetArrayPointer(
      _resources.ypVec,
    ).asTypedList(_length).setAll(0, yp0);
    final rc = raw.IDAReInit(
      _resources.memCell.value,
      t0,
      _resources.yVec,
      _resources.ypVec,
    );
    keepAlive(this);
    checkSundialsCode(
      rc,
      solver: 'IDA',
      operation: 'IDAReInit',
      detail: _resources.context.lastErrorMessage,
    );
    _currentT = t0;
  }

  /// Queries cumulative IDA solver statistics.
  IdaStats getStats() {
    _ensureNotDisposed();
    return using((arena) {
      final mem = _resources.memCell.value;
      final nSteps = arena<ffi.Long>();
      final nRes = arena<ffi.Long>();
      final nLinSetups = arena<ffi.Long>();
      final nErrFails = arena<ffi.Long>();
      final nNonlinIters = arena<ffi.Long>();
      final nRootEvals = arena<ffi.Long>();
      final lastOrder = arena<ffi.Int>();
      final lastStep = arena<raw.sunrealtype>();

      checkSundialsCode(
        raw.IDAGetNumSteps(mem, nSteps),
        solver: 'IDA',
        operation: 'IDAGetNumSteps',
      );
      checkSundialsCode(
        raw.IDAGetNumResEvals(mem, nRes),
        solver: 'IDA',
        operation: 'IDAGetNumResEvals',
      );
      checkSundialsCode(
        raw.IDAGetNumLinSolvSetups(mem, nLinSetups),
        solver: 'IDA',
        operation: 'IDAGetNumLinSolvSetups',
      );
      checkSundialsCode(
        raw.IDAGetNumErrTestFails(mem, nErrFails),
        solver: 'IDA',
        operation: 'IDAGetNumErrTestFails',
      );
      checkSundialsCode(
        raw.IDAGetNumNonlinSolvIters(mem, nNonlinIters),
        solver: 'IDA',
        operation: 'IDAGetNumNonlinSolvIters',
      );
      checkSundialsCode(
        raw.IDAGetNumGEvals(mem, nRootEvals),
        solver: 'IDA',
        operation: 'IDAGetNumGEvals',
      );
      checkSundialsCode(
        raw.IDAGetLastOrder(mem, lastOrder),
        solver: 'IDA',
        operation: 'IDAGetLastOrder',
      );
      checkSundialsCode(
        raw.IDAGetLastStep(mem, lastStep),
        solver: 'IDA',
        operation: 'IDAGetLastStep',
      );
      keepAlive(this);

      return IdaStats(
        numSteps: nSteps.value,
        numResEvals: nRes.value,
        numLinSolvSetups: nLinSetups.value,
        numErrTestFails: nErrFails.value,
        numNonlinSolvIters: nNonlinIters.value,
        numRootEvals: nRootEvals.value,
        lastOrder: lastOrder.value,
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

  Float64List _copyCurrentYp() {
    final copy = Float64List.fromList(
      raw.N_VGetArrayPointer(_resources.ypVec).asTypedList(_length),
    );
    keepAlive(this);
    return copy;
  }

  void _ensureNotDisposed() {
    if (_resources.disposed) {
      throw StateError('IdaSolver has already been disposed.');
    }
  }
}

/// Convenience one-shot wrapper that creates an [IdaSolver], optionally
/// computes consistent initial conditions when [calcIc] is `true`, integrates
/// over [tEval], and disposes the solver before returning.
DaeSolution solveDae({
  required double t0,
  required List<double> y0,
  required List<double> yp0,
  required List<double> tEval,
  required DaeResFn residual,
  double rtol = 1e-6,
  double atol = 1e-9,
  List<double>? atolVector,
  LinearSolverConfig linearSolver = const DenseLinearSolver(),
  DaeDenseJacFn? denseJac,
  DaeBandJacFn? bandJac,
  int rootCount = 0,
  DaeRootFn? rootFn,
  bool stopOnRoot = false,
  Float64List? variableIds,
  bool suppressAlgebraicError = false,
  Float64List? constraints,
  bool calcIc = false,
  bool calcIcComputeAllY = false,
  int maxSteps = 500,
  int? maxOrder,
  double? initStep,
  double? maxStep,
  SundialsContext? context,
}) {
  final solver = IdaSolver(
    t0: t0,
    y0: y0,
    yp0: yp0,
    residual: residual,
    rtol: rtol,
    atol: atol,
    atolVector: atolVector,
    linearSolver: linearSolver,
    denseJac: denseJac,
    bandJac: bandJac,
    rootCount: rootCount,
    rootFn: rootFn,
    variableIds: variableIds,
    suppressAlgebraicError: suppressAlgebraicError,
    constraints: constraints,
    maxSteps: maxSteps,
    maxOrder: maxOrder,
    initStep: initStep,
    maxStep: maxStep,
    context: context,
  );
  try {
    validateMonotonicTEval(tEval, t0);
    if (calcIc) {
      final tOut1 = tEval.firstWhere((t) => t != t0, orElse: () => t0 + 1.0);
      solver.calcIc(tOut1: tOut1, computeAllY: calcIcComputeAllY);
    }
    return solver.integrate(tEval, stopOnRoot: stopOnRoot);
  } finally {
    solver.dispose();
  }
}
