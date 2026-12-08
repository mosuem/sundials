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
import 'sensitivity.dart';
import 'vector.dart';

/// Right-hand-side callback $y' = f(t, y)$ for ODE solvers (CVODE / ARKODE).
///
/// [y] and [ydot] are zero-copy [Float64List] views over native `N_Vector`
/// buffers; write the derivative into [ydot] and do not retain either view
/// past the end of the call.
typedef OdeRhsFn = void Function(double t, Float64List y, Float64List ydot);

/// Rootfinding event callback $g(t, y) = 0$ for ODE solvers.
///
/// Write the `rootCount` event function values into [gout].
typedef OdeRootFn = void Function(double t, Float64List y, Float64List gout);

/// Analytical dense Jacobian callback $J = \partial f / \partial y$.
typedef OdeDenseJacFn =
    void Function(
      double t,
      Float64List y,
      Float64List fy,
      DenseJacobianView jac,
    );

/// Analytical banded Jacobian callback $J = \partial f / \partial y$.
typedef OdeBandJacFn =
    void Function(
      double t,
      Float64List y,
      Float64List fy,
      BandJacobianView jac,
    );

/// Linear multistep method used by [CvodeSolver].
enum CvodeMethod {
  /// Backward Differentiation Formulas (`CV_BDF`), suitable for stiff ODEs.
  bdf,

  /// Adams-Moulton formulas (`CV_ADAMS`), suitable for non-stiff ODEs.
  adams,
}

/// Cumulative runtime statistics reported by [CvodeSolver.getStats].
@immutable
final class CvodeStats {
  /// Creates an immutable snapshot of CVODE statistics.
  const CvodeStats({
    required this.numSteps,
    required this.numRhsEvals,
    required this.numLinSolvSetups,
    required this.numErrTestFails,
    required this.numNonlinSolvIters,
    required this.numRootEvals,
    required this.lastOrder,
    required this.lastStep,
  });

  /// Total number of internal integration steps taken.
  final int numSteps;

  /// Total number of right-hand-side function evaluations.
  final int numRhsEvals;

  /// Total number of linear solver setup calls.
  final int numLinSolvSetups;

  /// Total number of local error test failures.
  final int numErrTestFails;

  /// Total number of nonlinear solver iterations.
  final int numNonlinSolvIters;

  /// Total number of root function evaluations.
  final int numRootEvals;

  /// Method order used on the last internal step.
  final int lastOrder;

  /// Step size used on the last internal step.
  final double lastStep;

  @override
  String toString() =>
      'CvodeStats(steps: $numSteps, rhsEvals: $numRhsEvals, '
      'linSolvSetups: $numLinSolvSetups, errTestFails: $numErrTestFails, '
      'nonlinIters: $numNonlinSolvIters, rootEvals: $numRootEvals, '
      'lastOrder: $lastOrder, lastStep: $lastStep)';
}

/// Rootfinding event recorded during ODE integration.
@immutable
final class OdeEvent {
  /// Creates an immutable [OdeEvent].
  const OdeEvent({required this.t, required this.y, required this.rootsFound});

  /// Time at which one or more root functions crossed zero.
  final double t;

  /// Copy of the state vector at time [t].
  final Float64List y;

  /// Root status flags returned by SUNDIALS (`+1` increasing crossing,
  /// `-1` decreasing crossing, `0` no root for that component).
  final List<int> rootsFound;
}

/// Trajectory, events, and statistics produced by [CvodeSolver.integrate] or
/// [solveOde].
@immutable
final class OdeSolution {
  /// Creates an immutable [OdeSolution].
  const OdeSolution({
    required this.t,
    required this.y,
    required this.events,
    required this.stats,
    this.sensitivities,
  });

  /// Output time points.
  final List<double> t;

  /// State vector snapshots corresponding to [t].
  final List<Float64List> y;

  /// The sensitivities corresponding to [t], with [ForwardSensitivity], or
  /// `null` without.
  ///
  /// `sensitivities[k][i][j]` is $\partial y_j / \partial p_i$ at `t[k]`.
  final List<List<Float64List>>? sensitivities;

  /// Rootfinding events encountered during integration.
  final List<OdeEvent> events;

  /// Final solver statistics.
  final CvodeStats stats;
}

typedef _NativeCvRhsFn =
    ffi.Int Function(
      raw.sunrealtype t,
      raw.N_Vector y,
      raw.N_Vector ydot,
      ffi.Pointer<ffi.Void> userData,
    );

typedef _NativeCvRootFn =
    ffi.Int Function(
      raw.sunrealtype t,
      raw.N_Vector y,
      ffi.Pointer<raw.sunrealtype> gout,
      ffi.Pointer<ffi.Void> userData,
    );

typedef _NativeCvJacFn =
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

typedef _NativeCvSensRhs1Fn =
    ffi.Int Function(
      ffi.Int ns,
      raw.sunrealtype t,
      raw.N_Vector y,
      raw.N_Vector ydot,
      ffi.Int iS,
      raw.N_Vector yS,
      raw.N_Vector ySdot,
      ffi.Pointer<ffi.Void> userData,
      raw.N_Vector tmp1,
      raw.N_Vector tmp2,
    );

final class _CvodeResources {
  _CvodeResources({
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

  ffi.NativeCallable<_NativeCvRhsFn>? rhsCallable;
  ffi.NativeCallable<_NativeCvRootFn>? rootCallable;
  ffi.NativeCallable<_NativeCvJacFn>? jacCallable;
  ffi.NativeCallable<_NativeCvSensRhs1Fn>? sensRhsCallable;

  /// Keeps the native parameters alive, which CVODES points to.
  ForwardSensitivity? sensitivity;
  ffi.Pointer<raw.N_Vector> sensVectors = ffi.nullptr;
  int sensCount = 0;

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
      raw.CVodeFree(memCell);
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
    if (sensVectors != ffi.nullptr) {
      raw.N_VDestroyVectorArray(sensVectors, sensCount);
      sensVectors = ffi.nullptr;
    }
    if (yVec != ffi.nullptr) {
      raw.N_VDestroy(yVec);
      yVec = ffi.nullptr;
    }
    rhsCallable?.close();
    rhsCallable = null;
    rootCallable?.close();
    rootCallable = null;
    jacCallable?.close();
    jacCallable = null;
    sensRhsCallable?.close();
    sensRhsCallable = null;
    sensitivity = null;
    if (ownsContext) {
      context.dispose();
    }
  }
}

/// High-level CVODE/CVODES ODE initial-value problem solver supporting stiff
/// BDF and non-stiff Adams-Moulton methods, direct and Krylov linear solvers,
/// analytical dense/banded Jacobians, constraints, rootfinding, and forward
/// sensitivity analysis ([ForwardSensitivity]).
final class CvodeSolver implements ffi.Finalizable {
  /// Creates and initializes a [CvodeSolver] at initial time [t0] and state
  /// [y0] for the ODE system $y' = \text{rhs}(t, y)$.
  factory CvodeSolver({
    required double t0,
    required List<double> y0,
    required OdeRhsFn rhs,
    CvodeMethod method = CvodeMethod.bdf,
    double rtol = 1e-6,
    double atol = 1e-9,
    List<double>? atolVector,
    LinearSolverConfig linearSolver = const DenseLinearSolver(),
    OdeDenseJacFn? denseJac,
    OdeBandJacFn? bandJac,
    int rootCount = 0,
    OdeRootFn? rootFn,
    int maxSteps = 500,
    int? maxOrder,
    double? initStep,
    double? minStep,
    double? maxStep,
    Float64List? constraints,
    ForwardSensitivity? sensitivity,
    SundialsContext? context,
  }) {
    if (!t0.isFinite) {
      throw ArgumentError.value(t0, 't0', 'Must be finite.');
    }
    if (y0.isEmpty) {
      throw ArgumentError.value(y0.length, 'y0', 'Must not be empty.');
    }
    final n = y0.length;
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
    if (maxOrder != null && maxOrder <= 0) {
      throw ArgumentError.value(maxOrder, 'maxOrder', 'Must be positive.');
    }
    if (constraints != null && constraints.length != n) {
      throw ArgumentError.value(
        constraints.length,
        'constraints',
        'Expected length $n, got ${constraints.length}.',
      );
    }

    sensitivity?.checkStateLength(n);

    final ownsContext = context == null;
    final ctx = context ?? SundialsContext();
    final memCell = calloc<ffi.Pointer<ffi.Void>>();
    final resources = _CvodeResources(
      context: ctx,
      ownsContext: ownsContext,
      memCell: memCell,
    );

    try {
      ctx.clearLastError();
      final yVec = raw.N_VNew_Serial(n, ctx.pointer);
      if (yVec == ffi.nullptr) {
        throw const SundialsException(
          solver: 'CVODE',
          operation: 'N_VNew_Serial',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to allocate CVODE state vector.',
        );
      }
      resources.yVec = yVec;
      raw.N_VGetArrayPointer(yVec).asTypedList(n).setAll(0, y0);

      final lmm = switch (method) {
        CvodeMethod.bdf => raw.CV_BDF,
        CvodeMethod.adams => raw.CV_ADAMS,
      };
      final mem = raw.CVodeCreate(lmm, ctx.pointer);
      if (mem == ffi.nullptr) {
        throw SundialsException(
          solver: 'CVODE',
          operation: 'CVodeCreate',
          code: raw.CV_MEM_FAIL,
          message: 'Failed to allocate CVODE memory.',
          detail: ctx.lastErrorMessage,
        );
      }
      memCell.value = mem;

      final rhsCallable = ffi.NativeCallable<_NativeCvRhsFn>.isolateLocal((
        double t,
        raw.N_Vector y,
        raw.N_Vector ydot,
        ffi.Pointer<ffi.Void> userData,
      ) {
        try {
          final yView = raw.N_VGetArrayPointer(y).asTypedList(n);
          final ydotView = raw.N_VGetArrayPointer(ydot).asTypedList(n);
          rhs(t, yView, ydotView);
          return 0;
        } catch (error, stackTrace) {
          resources.pendingError = error;
          resources.pendingStackTrace = stackTrace;
          return -1;
        }
      }, exceptionalReturn: -1);
      resources.rhsCallable = rhsCallable;

      checkSundialsCode(
        raw.CVodeInit(mem, rhsCallable.nativeFunction, t0, yVec),
        solver: 'CVODE',
        operation: 'CVodeInit',
        detail: ctx.lastErrorMessage,
      );

      if (atolVector != null) {
        final atolVec = SundialsVector.fromList(atolVector, context: ctx);
        try {
          checkSundialsCode(
            raw.CVodeSVtolerances(mem, rtol, atolVec.pointer),
            solver: 'CVODE',
            operation: 'CVodeSVtolerances',
            detail: ctx.lastErrorMessage,
          );
        } finally {
          atolVec.dispose();
        }
      } else {
        checkSundialsCode(
          raw.CVodeSStolerances(mem, rtol, atol),
          solver: 'CVODE',
          operation: 'CVodeSStolerances',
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
        raw.CVodeSetLinearSolver(mem, lsPair.solver, lsPair.matrix),
        solver: 'CVODE',
        operation: 'CVodeSetLinearSolver',
        detail: ctx.lastErrorMessage,
      );

      if (denseJac != null) {
        final jacCallable = ffi.NativeCallable<_NativeCvJacFn>.isolateLocal((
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
          raw.CVodeSetJacFn(mem, jacCallable.nativeFunction),
          solver: 'CVODE',
          operation: 'CVodeSetJacFn',
          detail: ctx.lastErrorMessage,
        );
      } else if (bandJac != null) {
        final jacCallable = ffi.NativeCallable<_NativeCvJacFn>.isolateLocal((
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
          raw.CVodeSetJacFn(mem, jacCallable.nativeFunction),
          solver: 'CVODE',
          operation: 'CVodeSetJacFn',
          detail: ctx.lastErrorMessage,
        );
      }

      if (rootCount > 0 && rootFn != null) {
        final rootCallable = ffi.NativeCallable<_NativeCvRootFn>.isolateLocal((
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
          raw.CVodeRootInit(mem, rootCount, rootCallable.nativeFunction),
          solver: 'CVODE',
          operation: 'CVodeRootInit',
          detail: ctx.lastErrorMessage,
        );
      }

      checkSundialsCode(
        raw.CVodeSetMaxNumSteps(mem, maxSteps),
        solver: 'CVODE',
        operation: 'CVodeSetMaxNumSteps',
        detail: ctx.lastErrorMessage,
      );
      if (maxOrder != null) {
        checkSundialsCode(
          raw.CVodeSetMaxOrd(mem, maxOrder),
          solver: 'CVODE',
          operation: 'CVodeSetMaxOrd',
          detail: ctx.lastErrorMessage,
        );
      }
      if (initStep != null) {
        checkSundialsCode(
          raw.CVodeSetInitStep(mem, initStep),
          solver: 'CVODE',
          operation: 'CVodeSetInitStep',
          detail: ctx.lastErrorMessage,
        );
      }
      if (minStep != null) {
        checkSundialsCode(
          raw.CVodeSetMinStep(mem, minStep),
          solver: 'CVODE',
          operation: 'CVodeSetMinStep',
          detail: ctx.lastErrorMessage,
        );
      }
      if (maxStep != null) {
        checkSundialsCode(
          raw.CVodeSetMaxStep(mem, maxStep),
          solver: 'CVODE',
          operation: 'CVodeSetMaxStep',
          detail: ctx.lastErrorMessage,
        );
      }
      if (constraints != null) {
        final cVec = SundialsVector.fromList(constraints, context: ctx);
        try {
          checkSundialsCode(
            raw.CVodeSetConstraints(mem, cVec.pointer),
            solver: 'CVODE',
            operation: 'CVodeSetConstraints',
            detail: ctx.lastErrorMessage,
          );
        } finally {
          cVec.dispose();
        }
      }

      if (sensitivity != null) {
        _initSensitivity(resources, sensitivity, mem, n);
      }

      return CvodeSolver._(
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

  static int _sensitivityMethodCode(SensitivityMethod method) =>
      switch (method) {
        SensitivityMethod.simultaneous => raw.CV_SIMULTANEOUS,
        SensitivityMethod.staggered => raw.CV_STAGGERED,
      };

  static void _initSensitivity(
    _CvodeResources resources,
    ForwardSensitivity sensitivity,
    ffi.Pointer<ffi.Void> mem,
    int n,
  ) {
    final ctx = resources.context;
    final ns = sensitivity.count;
    resources.sensitivity = sensitivity;
    final yS = raw.N_VCloneVectorArray(ns, resources.yVec);
    if (yS == ffi.nullptr) {
      throw SundialsException(
        solver: 'CVODES',
        operation: 'N_VCloneVectorArray',
        code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
        message: 'Failed to allocate the sensitivity vectors.',
        detail: ctx.lastErrorMessage,
      );
    }
    resources.sensVectors = yS;
    resources.sensCount = ns;
    for (var i = 0; i < ns; i++) {
      sensitivity.initialSensitivity(
        i,
        raw.N_VGetArrayPointer(yS[i]).asTypedList(n),
      );
    }

    final ism = _sensitivityMethodCode(sensitivity.method);
    final sensRhs = sensitivity.rhs;
    if (sensRhs != null) {
      final callable = ffi.NativeCallable<_NativeCvSensRhs1Fn>.isolateLocal((
        int ns,
        double t,
        raw.N_Vector y,
        raw.N_Vector ydot,
        int iS,
        raw.N_Vector yS,
        raw.N_Vector ySdot,
        ffi.Pointer<ffi.Void> userData,
        raw.N_Vector tmp1,
        raw.N_Vector tmp2,
      ) {
        try {
          sensRhs(
            t,
            raw.N_VGetArrayPointer(y).asTypedList(n),
            raw.N_VGetArrayPointer(ydot).asTypedList(n),
            iS,
            raw.N_VGetArrayPointer(yS).asTypedList(n),
            raw.N_VGetArrayPointer(ySdot).asTypedList(n),
          );
          return 0;
        } catch (error, stackTrace) {
          resources.pendingError = error;
          resources.pendingStackTrace = stackTrace;
          return -1;
        }
      }, exceptionalReturn: -1);
      resources.sensRhsCallable = callable;
      checkSundialsCode(
        raw.CVodeSensInit1(mem, ns, ism, callable.nativeFunction, yS),
        solver: 'CVODES',
        operation: 'CVodeSensInit1',
        detail: ctx.lastErrorMessage,
      );
    } else {
      checkSundialsCode(
        raw.CVodeSensInit(mem, ns, ism, ffi.nullptr, yS),
        solver: 'CVODES',
        operation: 'CVodeSensInit',
        detail: ctx.lastErrorMessage,
      );
    }

    using((arena) {
      // CVODES copies the scales, but keeps the pointer to the parameters,
      // which the resources keep alive.
      final scales = arena<raw.sunrealtype>(ns);
      scales.asTypedList(ns).setAll(0, sensitivity.scales);
      checkSundialsCode(
        raw.CVodeSetSensParams(mem, sensitivity.pointer, scales, ffi.nullptr),
        solver: 'CVODES',
        operation: 'CVodeSetSensParams',
        detail: ctx.lastErrorMessage,
      );
    });
    checkSundialsCode(
      raw.CVodeSensEEtolerances(mem),
      solver: 'CVODES',
      operation: 'CVodeSensEEtolerances',
      detail: ctx.lastErrorMessage,
    );
    checkSundialsCode(
      raw.CVodeSetSensErrCon(mem, sensitivity.errorControl ? 1 : 0),
      solver: 'CVODES',
      operation: 'CVodeSetSensErrCon',
      detail: ctx.lastErrorMessage,
    );
  }

  CvodeSolver._(
    this._resources, {
    required int length,
    required int rootCount,
    required double currentT,
  }) : _length = length,
       _rootCount = rootCount,
       _currentT = currentT {
    _finalizer.attach(this, _resources, detach: this);
  }

  static final Finalizer<_CvodeResources> _finalizer =
      Finalizer<_CvodeResources>((resources) => resources.dispose());

  final _CvodeResources _resources;
  final int _length;

  /// Whether [step] was called since the creation or the last [reInit].
  bool _stepped = false;
  final int _rootCount;
  double _currentT;

  /// Number of state variables in the ODE system.
  int get length => _length;

  /// Current integration time.
  double get currentT => _currentT;

  /// Whether [dispose] has been called on this solver.
  bool get isDisposed => _resources.disposed;

  /// The forward sensitivity analysis of this solver, if any.
  ForwardSensitivity? get sensitivity => _resources.sensitivity;

  /// Returns the sensitivities at [currentT], one list per parameter of
  /// [sensitivity], where `[i][j]` is $\partial y_j / \partial p_i$.
  ///
  /// Throws a [StateError] if the solver was created without
  /// [ForwardSensitivity].
  List<Float64List> getSensitivities() {
    _ensureNotDisposed();
    if (_resources.sensitivity == null) {
      throw StateError('CvodeSolver was created without ForwardSensitivity.');
    }
    final sensitivity = _resources.sensitivity!;
    if (!_stepped) {
      // CVodeGetSens does not return the initial sensitivities before the
      // first step.
      return [
        for (var i = 0; i < sensitivity.count; i++)
          _initialSensitivity(sensitivity, i),
      ];
    }
    return using((arena) {
      final tRet = arena<raw.sunrealtype>();
      final yS = _resources.sensVectors;
      checkSundialsCode(
        raw.CVodeGetSens(_resources.memCell.value, tRet, yS),
        solver: 'CVODES',
        operation: 'CVodeGetSens',
        detail: _resources.context.lastErrorMessage,
      );
      final result = [
        for (var i = 0; i < _resources.sensCount; i++)
          Float64List.fromList(
            raw.N_VGetArrayPointer(yS[i]).asTypedList(_length),
          ),
      ];
      keepAlive(this);
      return result;
    });
  }

  /// Advances the ODE solution toward [tOut] using `CV_NORMAL`.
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
      final rc = raw.CVode(mem, tOut, _resources.yVec, tRetPtr, raw.CV_NORMAL);
      keepAlive(this);
      _stepped = true;
      _resources.rethrowPendingErrorIfAny();

      if (rc == raw.CV_ROOT_RETURN) {
        final rootsPtr = arena<ffi.Int>(_rootCount);
        final rootRc = raw.CVodeGetRootInfo(mem, rootsPtr);
        keepAlive(this);
        checkSundialsCode(
          rootRc,
          solver: 'CVODE',
          operation: 'CVodeGetRootInfo',
          detail: _resources.context.lastErrorMessage,
        );
        final roots = List<int>.generate(_rootCount, (i) => rootsPtr[i]);
        _currentT = tRetPtr.value;
        return (t: _currentT, y: _copyCurrentY(), rootsFound: roots);
      }

      if (rc != raw.CV_SUCCESS && rc != raw.CV_TSTOP_RETURN) {
        checkSundialsCode(
          rc,
          solver: 'CVODE',
          operation: 'CVode',
          detail: _resources.context.lastErrorMessage,
        );
      }

      _currentT = tRetPtr.value;
      return (t: _currentT, y: _copyCurrentY(), rootsFound: null);
    });
  }

  /// Integrates the ODE across strictly monotonic output times [tEval]
  /// (forward or backward from [currentT]).
  ///
  /// Any roots detected along the trajectory are recorded in
  /// [OdeSolution.events]. When [stopOnRoot] is `true`, integration stops at
  /// the first detected root and appends that root state to the output.
  OdeSolution integrate(List<double> tEval, {bool stopOnRoot = false}) {
    _ensureNotDisposed();
    validateMonotonicTEval(tEval, _currentT);

    final tOut = <double>[];
    final yOut = <Float64List>[];
    final events = <OdeEvent>[];
    final sensOut = _resources.sensitivity == null
        ? null
        : <List<Float64List>>[];

    var stopped = false;
    for (final tTarget in tEval) {
      if (tTarget == _currentT) {
        tOut.add(_currentT);
        yOut.add(_copyCurrentY());
        sensOut?.add(getSensitivities());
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
            sensOut?.add(getSensitivities());
            stopped = true;
            break;
          }
          if (result.t == tTarget) {
            tOut.add(result.t);
            yOut.add(result.y);
            sensOut?.add(getSensitivities());
            break;
          }
          continue;
        }
        tOut.add(result.t);
        yOut.add(result.y);
        sensOut?.add(getSensitivities());
        break;
      }

      if (stopped) {
        break;
      }
    }

    return OdeSolution(
      t: tOut,
      y: yOut,
      events: events,
      stats: getStats(),
      sensitivities: sensOut,
    );
  }

  /// Reinitializes the solver with a new initial time [t0] and state [y0]
  /// without reallocating native solver memory.
  ///
  /// With [sensitivity], the sensitivities restart from the initial ones.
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
    final rc = raw.CVodeReInit(_resources.memCell.value, t0, _resources.yVec);
    keepAlive(this);
    checkSundialsCode(
      rc,
      solver: 'CVODE',
      operation: 'CVodeReInit',
      detail: _resources.context.lastErrorMessage,
    );
    final sensitivity = _resources.sensitivity;
    if (sensitivity != null) {
      final yS = _resources.sensVectors;
      for (var i = 0; i < sensitivity.count; i++) {
        sensitivity.initialSensitivity(
          i,
          raw.N_VGetArrayPointer(yS[i]).asTypedList(_length),
        );
      }
      final sensRc = raw.CVodeSensReInit(
        _resources.memCell.value,
        _sensitivityMethodCode(sensitivity.method),
        yS,
      );
      keepAlive(this);
      checkSundialsCode(
        sensRc,
        solver: 'CVODES',
        operation: 'CVodeSensReInit',
        detail: _resources.context.lastErrorMessage,
      );
    }
    _currentT = t0;
    _stepped = false;
  }

  Float64List _initialSensitivity(ForwardSensitivity sensitivity, int index) {
    final initial = Float64List(_length);
    sensitivity.initialSensitivity(index, initial);
    return initial;
  }

  /// Queries cumulative CVODE solver statistics.
  CvodeStats getStats() {
    _ensureNotDisposed();
    return using((arena) {
      final mem = _resources.memCell.value;
      final nSteps = arena<ffi.Long>();
      final nRhs = arena<ffi.Long>();
      final nLinSetups = arena<ffi.Long>();
      final nErrFails = arena<ffi.Long>();
      final nNonlinIters = arena<ffi.Long>();
      final nRootEvals = arena<ffi.Long>();
      final lastOrder = arena<ffi.Int>();
      final lastStep = arena<raw.sunrealtype>();

      checkSundialsCode(
        raw.CVodeGetNumSteps(mem, nSteps),
        solver: 'CVODE',
        operation: 'CVodeGetNumSteps',
      );
      checkSundialsCode(
        raw.CVodeGetNumRhsEvals(mem, nRhs),
        solver: 'CVODE',
        operation: 'CVodeGetNumRhsEvals',
      );
      checkSundialsCode(
        raw.CVodeGetNumLinSolvSetups(mem, nLinSetups),
        solver: 'CVODE',
        operation: 'CVodeGetNumLinSolvSetups',
      );
      checkSundialsCode(
        raw.CVodeGetNumErrTestFails(mem, nErrFails),
        solver: 'CVODE',
        operation: 'CVodeGetNumErrTestFails',
      );
      checkSundialsCode(
        raw.CVodeGetNumNonlinSolvIters(mem, nNonlinIters),
        solver: 'CVODE',
        operation: 'CVodeGetNumNonlinSolvIters',
      );
      checkSundialsCode(
        raw.CVodeGetNumGEvals(mem, nRootEvals),
        solver: 'CVODE',
        operation: 'CVodeGetNumGEvals',
      );
      checkSundialsCode(
        raw.CVodeGetLastOrder(mem, lastOrder),
        solver: 'CVODE',
        operation: 'CVodeGetLastOrder',
      );
      checkSundialsCode(
        raw.CVodeGetLastStep(mem, lastStep),
        solver: 'CVODE',
        operation: 'CVodeGetLastStep',
      );
      keepAlive(this);

      return CvodeStats(
        numSteps: nSteps.value,
        numRhsEvals: nRhs.value,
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

  void _ensureNotDisposed() {
    if (_resources.disposed) {
      throw StateError('CvodeSolver has already been disposed.');
    }
  }
}

/// Convenience one-shot wrapper that creates a [CvodeSolver], integrates over
/// [tEval], and disposes the solver before returning.
OdeSolution solveOde({
  required double t0,
  required List<double> y0,
  required List<double> tEval,
  required OdeRhsFn rhs,
  CvodeMethod method = CvodeMethod.bdf,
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
  int? maxOrder,
  double? initStep,
  double? minStep,
  double? maxStep,
  Float64List? constraints,
  ForwardSensitivity? sensitivity,
  SundialsContext? context,
}) {
  final solver = CvodeSolver(
    t0: t0,
    y0: y0,
    rhs: rhs,
    method: method,
    rtol: rtol,
    atol: atol,
    atolVector: atolVector,
    linearSolver: linearSolver,
    denseJac: denseJac,
    bandJac: bandJac,
    rootCount: rootCount,
    rootFn: rootFn,
    maxSteps: maxSteps,
    maxOrder: maxOrder,
    initStep: initStep,
    minStep: minStep,
    maxStep: maxStep,
    constraints: constraints,
    sensitivity: sensitivity,
    context: context,
  );
  try {
    return solver.integrate(tEval, stopOnRoot: stopOnRoot);
  } finally {
    solver.dispose();
  }
}

/// Validates that [tEval] is non-empty, finite, strictly monotonic, and
/// consistent in direction with [currentT].
@internal
void validateMonotonicTEval(List<double> tEval, double currentT) {
  if (tEval.isEmpty) {
    throw ArgumentError.value(tEval.length, 'tEval', 'Must not be empty.');
  }
  for (var i = 0; i < tEval.length; i++) {
    if (!tEval[i].isFinite) {
      throw ArgumentError.value(tEval[i], 'tEval[$i]', 'Must be finite.');
    }
  }
  if (tEval.length == 1) {
    return;
  }
  final firstDiff = tEval[1] - tEval[0];
  if (firstDiff == 0.0) {
    throw ArgumentError.value(
      tEval,
      'tEval',
      'Output times must be strictly monotonic (duplicate at index 1).',
    );
  }
  final forward = firstDiff > 0.0;
  if (forward && tEval[0] < currentT) {
    throw ArgumentError(
      'Forward tEval starting at ${tEval[0]} cannot precede currentT ($currentT).',
    );
  }
  if (!forward && tEval[0] > currentT) {
    throw ArgumentError(
      'Backward tEval starting at ${tEval[0]} cannot exceed currentT ($currentT).',
    );
  }
  for (var i = 2; i < tEval.length; i++) {
    final diff = tEval[i] - tEval[i - 1];
    if (forward ? diff <= 0.0 : diff >= 0.0) {
      throw ArgumentError.value(
        tEval,
        'tEval',
        'Output times must be strictly monotonic (violation at index $i).',
      );
    }
  }
}
