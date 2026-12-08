// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

import 'cvode.dart';

/// Analytical right-hand side of the sensitivity equations of parameter
/// [index] for [ForwardSensitivity.rhs].
///
/// Write $\dot s_i = (\partial f / \partial y) s_i + \partial f / \partial p_i$
/// into [sdot], where [s] is the sensitivity $s_i = \partial y / \partial p_i$,
/// [y] the state and [ydot] the right-hand side $f(t, y)$ at [t]. All lists
/// are zero-copy views over native memory, so do not retain them past the end
/// of the call.
typedef OdeSensRhsFn =
    void Function(
      double t,
      Float64List y,
      Float64List ydot,
      int index,
      Float64List s,
      Float64List sdot,
    );

/// How CVODES corrects the sensitivities in each step.
enum SensitivityMethod {
  /// Solves the state and sensitivity equations as one system
  /// (`CV_SIMULTANEOUS`).
  simultaneous,

  /// Corrects the sensitivities after the state has converged
  /// (`CV_STAGGERED`), which is often cheaper with many parameters.
  staggered,
}

/// Forward sensitivity analysis for [CvodeSolver], which also computes the
/// sensitivities $s_i = \partial y / \partial p_i$ of the solution to the
/// [parameters] $p$ of the right-hand side.
///
/// The right-hand side reads the parameters from [parameters], so that CVODES
/// can perturb them to approximate the sensitivity equations by finite
/// differences:
///
/// ```dart
/// final sensitivity = ForwardSensitivity(parameters: [0.5]);
/// final p = sensitivity.parameters;
/// final solution = solveOde(
///   t0: 0,
///   y0: [1],
///   tEval: [1, 2],
///   rhs: (t, y, ydot) => ydot[0] = -p[0] * y[0],
///   sensitivity: sensitivity,
/// );
/// print(solution.sensitivities![1][0]); // dy/dp at t = 2
/// ```
///
/// With an analytical [rhs] for the sensitivity equations, CVODES does not
/// need finite differences, which is more accurate. Very tight tolerances, of
/// `rtol` below ~1e-9, make the finite differences expensive, so use an
/// analytical [rhs] for those.
///
/// [parameters] lives in native memory, which is freed by a finalizer once
/// this object and all solvers using it are unreachable.
final class ForwardSensitivity implements ffi.Finalizable {
  /// Creates the sensitivity configuration for the given parameter values.
  ///
  /// [parameterScales] are the magnitudes $\bar p_i$ of the parameters, which
  /// scale the finite differences and the error tolerances of the
  /// sensitivities. They default to $|p_i|$, or 1 for parameters which are
  /// zero.
  ///
  /// [initialSensitivities] are the sensitivities at the initial time, one
  /// list of the length of the state per parameter. They default to zero,
  /// which is right unless the initial state depends on the parameters.
  ///
  /// With [errorControl], the sensitivities take part in the local error test
  /// of each step, otherwise only the state does.
  factory ForwardSensitivity({
    required List<double> parameters,
    List<double>? parameterScales,
    List<List<double>>? initialSensitivities,
    OdeSensRhsFn? rhs,
    SensitivityMethod method = SensitivityMethod.simultaneous,
    bool errorControl = true,
  }) {
    if (parameters.isEmpty) {
      throw ArgumentError.value(parameters, 'parameters', 'Must not be empty.');
    }
    for (var i = 0; i < parameters.length; i++) {
      if (!parameters[i].isFinite) {
        throw ArgumentError.value(
          parameters[i],
          'parameters[$i]',
          'Must be finite.',
        );
      }
    }
    final scales = Float64List(parameters.length);
    if (parameterScales != null) {
      if (parameterScales.length != parameters.length) {
        throw ArgumentError.value(
          parameterScales.length,
          'parameterScales',
          'Expected length ${parameters.length}, got '
              '${parameterScales.length}.',
        );
      }
      for (var i = 0; i < parameters.length; i++) {
        final scale = parameterScales[i];
        if (!scale.isFinite || scale == 0) {
          throw ArgumentError.value(
            scale,
            'parameterScales[$i]',
            'Must be finite and non-zero.',
          );
        }
        scales[i] = scale.abs();
      }
    } else {
      for (var i = 0; i < parameters.length; i++) {
        scales[i] = parameters[i] == 0 ? 1.0 : parameters[i].abs();
      }
    }
    List<Float64List>? initial;
    if (initialSensitivities != null) {
      if (initialSensitivities.length != parameters.length) {
        throw ArgumentError.value(
          initialSensitivities.length,
          'initialSensitivities',
          'Expected one list per parameter (${parameters.length}), got '
              '${initialSensitivities.length}.',
        );
      }
      initial = [
        for (final s in initialSensitivities)
          Float64List.fromList(List<double>.of(s)),
      ];
    }

    final pointer = calloc<ffi.Double>(parameters.length);
    pointer.asTypedList(parameters.length).setAll(0, parameters);
    return ForwardSensitivity._(
      pointer,
      parameters.length,
      scales,
      initial,
      rhs,
      method,
      errorControl,
    );
  }

  ForwardSensitivity._(
    this._pointer,
    this.count,
    this._scales,
    this._initialSensitivities,
    this.rhs,
    this.method,
    this.errorControl,
  ) {
    _finalizer.attach(this, _pointer.cast());
  }

  static final ffi.NativeFinalizer _finalizer = ffi.NativeFinalizer(
    calloc.nativeFree,
  );

  final ffi.Pointer<ffi.Double> _pointer;
  final Float64List _scales;
  final List<Float64List>? _initialSensitivities;

  /// The number of parameters.
  final int count;

  /// The analytical right-hand side of the sensitivity equations, or `null`
  /// to approximate them by finite differences.
  final OdeSensRhsFn? rhs;

  /// How CVODES corrects the sensitivities in each step.
  final SensitivityMethod method;

  /// Whether the sensitivities take part in the local error test.
  final bool errorControl;

  /// The parameter values, which the right-hand side of the ODE reads.
  ///
  /// This is a view over native memory, which CVODES perturbs during the
  /// finite difference approximation of the sensitivity equations. Changing
  /// it between integrations changes the parameters of the model, for
  /// example before [CvodeSolver.reInit].
  Float64List get parameters => _pointer.asTypedList(count);

  /// The native parameter array, for `CVodeSetSensParams`.
  @internal
  ffi.Pointer<ffi.Double> get pointer => _pointer;

  /// The scales of the parameters, for `CVodeSetSensParams`.
  @internal
  Float64List get scales => _scales;

  /// Writes the initial sensitivity of parameter [index] into [target].
  @internal
  void initialSensitivity(int index, Float64List target) {
    final initial = _initialSensitivities;
    if (initial == null) {
      target.fillRange(0, target.length, 0.0);
    } else {
      target.setAll(0, initial[index]);
    }
  }

  /// Throws if the initial sensitivities do not match a state of [length].
  @internal
  void checkStateLength(int length) {
    final initial = _initialSensitivities;
    if (initial == null) {
      return;
    }
    for (var i = 0; i < initial.length; i++) {
      if (initial[i].length != length) {
        throw ArgumentError.value(
          initial[i].length,
          'initialSensitivities[$i]',
          'Expected the length of the state ($length), got '
              '${initial[i].length}.',
        );
      }
    }
  }
}
