// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sundials_solvers/sundials_solvers.dart';

void main() {
  // 1. Linked SUNDIALS library version.
  final version = sundialsVersion();
  print('SUNDIALS version: $version');
  if (!version.startsWith('7.')) {
    throw StateError('Expected SUNDIALS 7.x, got "$version".');
  }

  // 2. CVODE (BDF + rootfinding): Stiff Van der Pol oscillator (mu = 100).
  //    y0' = y1
  //    y1' = mu * (1 - y0^2) * y1 - y0
  const mu = 100.0;
  final vdp = solveOde(
    t0: 0.0,
    y0: [2.0, 0.0],
    tEval: [0.0, 50.0, 100.0, 170.0],
    rhs: (t, y, ydot) {
      ydot[0] = y[1];
      ydot[1] = mu * (1.0 - y[0] * y[0]) * y[1] - y[0];
    },
    method: CvodeMethod.bdf,
    rtol: 1e-7,
    atol: 1e-9,
    maxSteps: 5000,
    rootCount: 1,
    rootFn: (t, y, gout) {
      gout[0] = y[0];
    },
  );
  print(
    'CVODE Van der Pol: ${vdp.stats.numSteps} steps, '
    '${vdp.events.length} zero crossings, '
    'y(170) = [${vdp.y.last[0].toStringAsFixed(4)}, '
    '${vdp.y.last[1].toStringAsFixed(4)}]',
  );
  if (vdp.events.isEmpty || vdp.events.first.y[0].abs() > 1e-6) {
    throw StateError('Expected Van der Pol zero-crossing root event.');
  }

  // 3. CVODES forward sensitivity: how the solution of the logistic equation
  //    y' = r * y * (1 - y / K) depends on the growth rate r and the capacity
  //    K. The right-hand side reads the parameters from the sensitivity, so
  //    that CVODES can perturb them.
  final sensitivity = ForwardSensitivity(parameters: [0.8, 10.0]);
  final p = sensitivity.parameters;
  final logistic = solveOde(
    t0: 0.0,
    y0: [1.0],
    tEval: [5.0],
    rhs: (t, y, ydot) {
      ydot[0] = p[0] * y[0] * (1.0 - y[0] / p[1]);
    },
    rtol: 1e-8,
    atol: 1e-10,
    sensitivity: sensitivity,
  );
  // Exact: y = K / (1 + (K - 1) * exp(-r t)) for y(0) = 1.
  final e = math.exp(-0.8 * 5.0);
  final denominator = 1.0 + 9.0 * e;
  final exactDr = 10.0 * 9.0 * 5.0 * e / (denominator * denominator);
  final exactDk = (denominator - 10.0 * e) / (denominator * denominator);
  final [dr, dk] = logistic.sensitivities!.last;
  print(
    'CVODES sensitivities at t = 5: dy/dr = ${dr[0].toStringAsFixed(6)}, '
    'dy/dK = ${dk[0].toStringAsFixed(6)}',
  );
  if ((dr[0] - exactDr).abs() > 1e-5 || (dk[0] - exactDk).abs() > 1e-5) {
    throw StateError('CVODES sensitivity check failed.');
  }

  // 4. ARKODE (IMEX): Stiff linear decay + non-stiff harmonic forcing.
  //    y' = -50 * y + cos(t),  y(0) = 1
  const lambda = 50.0;
  final ark = solveArkode(
    t0: 0.0,
    y0: [1.0],
    tEval: [0.0, 0.5, 1.0],
    mode: ArkodeMode.imex,
    fExplicit: (t, y, ydot) {
      ydot[0] = math.cos(t);
    },
    fImplicit: (t, y, ydot) {
      ydot[0] = -lambda * y[0];
    },
    rtol: 1e-8,
    atol: 1e-10,
  );
  const tEnd = 1.0;
  final c = 1.0 - lambda / (lambda * lambda + 1.0);
  final exactArk =
      c * math.exp(-lambda * tEnd) +
      (lambda * math.cos(tEnd) + math.sin(tEnd)) / (lambda * lambda + 1.0);
  final arkErr = (ark.y.last[0] - exactArk).abs();
  print(
    'ARKODE IMEX: y(1) = ${ark.y.last[0].toStringAsFixed(8)} '
    '(err = ${arkErr.toStringAsExponential(2)}, ${ark.stats.numSteps} steps)',
  );
  if (arkErr > 1e-6) {
    throw StateError('ARKODE IMEX error too large: $arkErr');
  }

  // 5. IDA (DAE with consistent IC calculation): Robertson chemical kinetics.
  //    y0' = -0.04*y0 + 1e4*y1*y2
  //    y1' =  0.04*y0 - 1e4*y1*y2 - 3e7*y1^2
  //    0   =  y0 + y1 + y2 - 1  (algebraic conservation constraint)
  final robertson = solveDae(
    t0: 0.0,
    y0: [1.0, 0.0, 0.0],
    yp0: [0.0, 0.0, 0.0],
    tEval: [0.0, 0.4, 4.0, 40.0, 400.0],
    residual: (t, y, yp, r) {
      r[0] = yp[0] + 0.04 * y[0] - 1e4 * y[1] * y[2];
      r[1] = yp[1] - 0.04 * y[0] + 1e4 * y[1] * y[2] + 3e7 * y[1] * y[1];
      r[2] = y[0] + y[1] + y[2] - 1.0;
    },
    variableIds: Float64List.fromList([1.0, 1.0, 0.0]),
    rtol: 1e-6,
    atolVector: [1e-8, 1e-14, 1e-6],
    calcIc: true,
    maxSteps: 2000,
  );
  final yRob = robertson.y.last;
  final massErr = (yRob[0] + yRob[1] + yRob[2] - 1.0).abs();
  print(
    'IDA Robertson: y(400) = [${yRob[0].toStringAsFixed(5)}, '
    '${yRob[1].toStringAsExponential(3)}, ${yRob[2].toStringAsFixed(5)}], '
    'mass err = ${massErr.toStringAsExponential(2)}',
  );
  if (massErr > 1e-7 || (yRob[0] - 0.4505).abs() > 5e-3) {
    throw StateError('IDA Robertson solution mismatch: y=$yRob');
  }

  // 6. KINSOL (line-search Newton): 2D nonlinear system.
  //    u0^2 + u1^2 - 4 = 0
  //    u0 - u1^2       = 0
  final kin = solveNonlinear(
    initialGuess: [1.0, 1.0],
    system: (u, f) {
      f[0] = u[0] * u[0] + u[1] * u[1] - 4.0;
      f[1] = u[0] - u[1] * u[1];
    },
    strategy: KinsolStrategy.lineSearch,
    funcNormTol: 1e-12,
  );
  final exactU0 = (-1.0 + math.sqrt(17.0)) / 2.0;
  final exactU1 = math.sqrt(exactU0);
  final kinErr = math.max(
    (kin.u[0] - exactU0).abs(),
    (kin.u[1] - exactU1).abs(),
  );
  print(
    'KINSOL 2D: u = [${kin.u[0].toStringAsFixed(8)}, '
    '${kin.u[1].toStringAsFixed(8)}] '
    '(err = ${kinErr.toStringAsExponential(2)}, '
    '${kin.stats.numNonlinSolvIters} iters)',
  );
  if (kinErr > 1e-10 || kin.residualNorm > 1e-10) {
    throw StateError('KINSOL accuracy check failed: err=$kinErr');
  }
}
