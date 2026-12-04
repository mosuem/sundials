// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

@Tags(['tier1'])
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sundials_solvers/sundials_solvers.dart';
import 'package:test/test.dart';

import 'helpers/assertions.dart';
import 'helpers/oracle_client.dart';

void main() {
  OracleClient? oracle;

  setUpAll(() async {
    oracle = await OracleClient.tryStart();
  });

  tearDownAll(() async {
    await oracle?.close();
  });

  group('Tier 1: exponential_decay', () {
    const lambdas = [0.1, 1.0, 5.0];
    const y0 = [1.0, 2.0, 0.5];
    const tEval = [0.1, 0.5, 1.0, 2.0, 4.0];

    void decayRhs(double t, Float64List y, Float64List ydot) {
      for (var i = 0; i < lambdas.length; i++) {
        ydot[i] = -lambdas[i] * y[i];
      }
    }

    List<Float64List> exactTrajectory() => [
      for (final t in tEval)
        Float64List.fromList([
          for (var i = 0; i < lambdas.length; i++)
            y0[i] * math.exp(-lambdas[i] * t),
        ]),
    ];

    test('CVODE BDF/Adams and ARKODE explicit/implicit match analytical', () {
      final exact = exactTrajectory();

      final cvBdf = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        method: CvodeMethod.bdf,
        rtol: 1e-10,
        atol: 1e-12,
        rhs: decayRhs,
      );
      final cvAdams = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        method: CvodeMethod.adams,
        rtol: 1e-10,
        atol: 1e-12,
        rhs: decayRhs,
      );
      final arkExp = solveArkode(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        mode: ArkodeMode.explicit,
        rtol: 1e-10,
        atol: 1e-12,
        fExplicit: decayRhs,
      );
      final arkImp = solveArkode(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        mode: ArkodeMode.implicit,
        rtol: 1e-10,
        atol: 1e-12,
        fImplicit: decayRhs,
      );

      expectCloseTrajectory(
        cvBdf.y,
        exact,
        times: tEval,
        rtol: 1e-7,
        atol: 1e-9,
        reason: 'CVODE BDF exponential_decay',
      );
      expectCloseTrajectory(
        cvAdams.y,
        exact,
        times: tEval,
        rtol: 1e-7,
        atol: 1e-9,
        reason: 'CVODE Adams exponential_decay',
      );
      expectCloseTrajectory(
        arkExp.y,
        exact,
        times: tEval,
        rtol: 1e-7,
        atol: 1e-9,
        reason: 'ARKODE explicit exponential_decay',
      );
      expectCloseTrajectory(
        arkImp.y,
        exact,
        times: tEval,
        rtol: 1e-7,
        atol: 1e-9,
        reason: 'ARKODE implicit exponential_decay',
      );
    });

    test(
      'matches SciPy solve_ivp oracle on multi-rate exponential_decay',
      () async {
        final client = oracle;
        if (client == null) {
          markTestSkipped('SciPy oracle unavailable (ORACLE_PYTHON unset)');
          return;
        }

        final ref = await client.solveIvp(
          system: 'exponential_decay',
          y0: y0,
          tEval: tEval,
          params: {'lambdas': lambdas},
        );

        final cvSol = solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          method: CvodeMethod.adams,
          rtol: 1e-10,
          atol: 1e-12,
          rhs: decayRhs,
        );
        final arkSol = solveArkode(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          mode: ArkodeMode.explicit,
          rtol: 1e-10,
          atol: 1e-12,
          fExplicit: decayRhs,
        );

        expectCloseTrajectory(
          cvSol.y,
          ref.y,
          times: tEval,
          rtol: 1e-7,
          atol: 1e-9,
          reason: 'CVODE vs SciPy exponential_decay',
        );
        expectCloseTrajectory(
          arkSol.y,
          ref.y,
          times: tEval,
          rtol: 1e-7,
          atol: 1e-9,
          reason: 'ARKODE vs SciPy exponential_decay',
        );
      },
    );
  });

  group('Tier 1: harmonic_oscillator', () {
    const omega = 2.0;
    const zeta = 0.15;
    const y0 = [1.0, 0.0];
    const tEval = [0.5, 1.5, 3.0, 5.0, 8.0];

    void dampedRhs(double t, Float64List y, Float64List ydot) {
      ydot[0] = y[1];
      ydot[1] = -omega * omega * y[0] - 2.0 * zeta * omega * y[1];
    }

    List<Float64List> exactDamped() {
      final wd = omega * math.sqrt(1.0 - zeta * zeta);
      final decayRate = zeta * omega;
      return [
        for (final t in tEval)
          Float64List.fromList([
            math.exp(-decayRate * t) *
                (math.cos(wd * t) + (decayRate / wd) * math.sin(wd * t)),
            -math.exp(-decayRate * t) *
                ((omega * omega) / wd) *
                math.sin(wd * t),
          ]),
      ];
    }

    test('underdamped oscillator matches exact analytical solution', () {
      final exact = exactDamped();

      final cvSol = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        method: CvodeMethod.adams,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 5000,
        rhs: dampedRhs,
      );
      final arkSol = solveArkode(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        mode: ArkodeMode.explicit,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 5000,
        fExplicit: dampedRhs,
      );

      expectCloseTrajectory(
        cvSol.y,
        exact,
        times: tEval,
        rtol: 1e-7,
        atol: 1e-9,
        reason: 'CVODE underdamped harmonic_oscillator',
      );
      expectCloseTrajectory(
        arkSol.y,
        exact,
        times: tEval,
        rtol: 1e-7,
        atol: 1e-9,
        reason: 'ARKODE underdamped harmonic_oscillator',
      );
    });

    test('matches SciPy solve_ivp oracle on harmonic_oscillator', () async {
      final client = oracle;
      if (client == null) {
        markTestSkipped('SciPy oracle unavailable (ORACLE_PYTHON unset)');
        return;
      }

      final ref = await client.solveIvp(
        system: 'harmonic_oscillator',
        y0: y0,
        tEval: tEval,
        params: {'omega': omega, 'zeta': zeta},
      );

      final cvSol = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        method: CvodeMethod.bdf,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 5000,
        rhs: dampedRhs,
      );
      final arkSol = solveArkode(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        mode: ArkodeMode.implicit,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 5000,
        fImplicit: dampedRhs,
      );

      expectCloseTrajectory(
        cvSol.y,
        ref.y,
        times: tEval,
        rtol: 1e-7,
        atol: 1e-9,
        reason: 'CVODE vs SciPy harmonic_oscillator',
      );
      expectCloseTrajectory(
        arkSol.y,
        ref.y,
        times: tEval,
        rtol: 1e-7,
        atol: 1e-9,
        reason: 'ARKODE vs SciPy harmonic_oscillator',
      );
    });
  });

  group('Tier 1: lotka_volterra', () {
    const alpha = 1.5;
    const beta = 1.0;
    const gamma = 3.0;
    const delta = 1.0;
    const y0 = [10.0, 5.0];
    const tEval = [0.5, 1.5, 3.0, 5.0, 8.0, 12.0];

    void lvRhs(double t, Float64List y, Float64List ydot) {
      final u = y[0];
      final v = y[1];
      ydot[0] = alpha * u - beta * u * v;
      ydot[1] = delta * u * v - gamma * v;
    }

    double invariant(Float64List y) =>
        delta * y[0] -
        gamma * math.log(y[0]) +
        beta * y[1] -
        alpha * math.log(y[1]);

    test('conserves Lotka-Volterra Hamiltonian invariant across solvers', () {
      final h0 = invariant(Float64List.fromList(y0));

      final cvAdams = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        method: CvodeMethod.adams,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 10000,
        rhs: lvRhs,
      );
      final cvBdf = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        method: CvodeMethod.bdf,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 10000,
        rhs: lvRhs,
      );
      final arkExp = solveArkode(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        mode: ArkodeMode.explicit,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 10000,
        fExplicit: lvRhs,
      );

      for (var k = 0; k < tEval.length; k++) {
        expectCloseScalar(
          invariant(cvAdams.y[k]),
          h0,
          rtol: 1e-6,
          atol: 1e-8,
          reason: 'CVODE Adams Lotka-Volterra invariant at t=${tEval[k]}',
        );
        expectCloseScalar(
          invariant(cvBdf.y[k]),
          h0,
          rtol: 1e-6,
          atol: 1e-8,
          reason: 'CVODE BDF Lotka-Volterra invariant at t=${tEval[k]}',
        );
        expectCloseScalar(
          invariant(arkExp.y[k]),
          h0,
          rtol: 1e-6,
          atol: 1e-8,
          reason: 'ARKODE explicit Lotka-Volterra invariant at t=${tEval[k]}',
        );
      }

      expectCloseTrajectory(
        cvBdf.y,
        cvAdams.y,
        times: tEval,
        rtol: 1e-6,
        atol: 1e-8,
        reason: 'CVODE BDF vs Adams Lotka-Volterra',
      );
      expectCloseTrajectory(
        arkExp.y,
        cvAdams.y,
        times: tEval,
        rtol: 1e-6,
        atol: 1e-8,
        reason: 'ARKODE explicit vs CVODE Adams Lotka-Volterra',
      );
    });

    test('matches SciPy DOP853 oracle on lotka_volterra', () async {
      final client = oracle;
      if (client == null) {
        markTestSkipped('SciPy oracle unavailable (ORACLE_PYTHON unset)');
        return;
      }

      final ref = await client.solveIvp(
        system: 'lotka_volterra',
        y0: y0,
        tEval: tEval,
        params: {'alpha': alpha, 'beta': beta, 'gamma': gamma, 'delta': delta},
        method: 'DOP853',
      );

      final cvSol = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        method: CvodeMethod.adams,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 10000,
        rhs: lvRhs,
      );
      final arkSol = solveArkode(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        mode: ArkodeMode.explicit,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 10000,
        fExplicit: lvRhs,
      );

      expectCloseTrajectory(
        cvSol.y,
        ref.y,
        times: tEval,
        rtol: 1e-6,
        atol: 1e-8,
        reason: 'CVODE vs SciPy lotka_volterra',
      );
      expectCloseTrajectory(
        arkSol.y,
        ref.y,
        times: tEval,
        rtol: 1e-6,
        atol: 1e-8,
        reason: 'ARKODE vs SciPy lotka_volterra',
      );
    });
  });

  group('Tier 1: linear_system (non-stiff and stiff)', () {
    test('stiff linear system matches exact analytical solution across CVODE, '
        'ARKODE implicit, and ARKODE IMEX', () {
      // y0' = -1000*y0 + y1, y1' = -y1, y(0) = [1, 1].
      const tEval = [0.001, 0.01, 0.1, 0.5, 2.0];
      final exact = [
        for (final t in tEval)
          Float64List.fromList([
            (998.0 / 999.0) * math.exp(-1000.0 * t) + math.exp(-t) / 999.0,
            math.exp(-t),
          ]),
      ];

      void fullRhs(double t, Float64List y, Float64List ydot) {
        ydot[0] = -1000.0 * y[0] + y[1];
        ydot[1] = -y[1];
      }

      final cvBdf = solveOde(
        t0: 0.0,
        y0: [1.0, 1.0],
        tEval: tEval,
        method: CvodeMethod.bdf,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 10000,
        rhs: fullRhs,
      );

      final arkImp = solveArkode(
        t0: 0.0,
        y0: [1.0, 1.0],
        tEval: tEval,
        mode: ArkodeMode.implicit,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 10000,
        fImplicit: fullRhs,
      );

      // IMEX splitting: stiff diagonal implicit, coupling + slow decay explicit.
      final arkImex = solveArkode(
        t0: 0.0,
        y0: [1.0, 1.0],
        tEval: tEval,
        mode: ArkodeMode.imex,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 10000,
        fExplicit: (t, y, ydot) {
          ydot[0] = y[1];
          ydot[1] = -y[1];
        },
        fImplicit: (t, y, ydot) {
          ydot[0] = -1000.0 * y[0];
          ydot[1] = 0.0;
        },
        denseJac: (t, y, fy, jac) {
          jac.set(0, 0, -1000.0);
          jac.set(0, 1, 0.0);
          jac.set(1, 0, 0.0);
          jac.set(1, 1, 0.0);
        },
      );

      expectCloseTrajectory(
        cvBdf.y,
        exact,
        times: tEval,
        rtol: 1e-6,
        atol: 1e-9,
        reason: 'CVODE BDF stiff linear_system',
      );
      expectCloseTrajectory(
        arkImp.y,
        exact,
        times: tEval,
        rtol: 1e-6,
        atol: 1e-9,
        reason: 'ARKODE implicit stiff linear_system',
      );
      expectCloseTrajectory(
        arkImex.y,
        exact,
        times: tEval,
        rtol: 1e-6,
        atol: 1e-9,
        reason: 'ARKODE IMEX stiff linear_system',
      );
    });

    test(
      'matches SciPy solve_ivp oracle on non-stiff and stiff linear_system',
      () async {
        final client = oracle;
        if (client == null) {
          markTestSkipped('SciPy oracle unavailable (ORACLE_PYTHON unset)');
          return;
        }

        // Non-stiff coupled linear system with inhomogeneous forcing b.
        const tEvalNonStiff = [0.25, 1.0, 2.5, 5.0];
        final refNonStiff = await client.solveIvp(
          system: 'linear_system',
          y0: [1.0, -0.5],
          tEval: tEvalNonStiff,
          params: {
            'A': [
              [-1.0, 0.5],
              [-0.5, -2.0],
            ],
            'b': [0.2, -0.3],
          },
        );

        final cvNonStiff = solveOde(
          t0: 0.0,
          y0: [1.0, -0.5],
          tEval: tEvalNonStiff,
          method: CvodeMethod.adams,
          rtol: 1e-10,
          atol: 1e-12,
          rhs: (t, y, ydot) {
            ydot[0] = -1.0 * y[0] + 0.5 * y[1] + 0.2;
            ydot[1] = -0.5 * y[0] - 2.0 * y[1] - 0.3;
          },
        );
        expectCloseTrajectory(
          cvNonStiff.y,
          refNonStiff.y,
          times: tEvalNonStiff,
          rtol: 1e-7,
          atol: 1e-9,
          reason: 'CVODE Adams vs SciPy non-stiff linear_system',
        );

        // Stiff linear system against SciPy Radau.
        const tEvalStiff = [0.001, 0.01, 0.1, 1.0];
        final refStiff = await client.solveIvp(
          system: 'linear_system',
          y0: [1.0, 1.0],
          tEval: tEvalStiff,
          params: {
            'A': [
              [-1000.0, 1.0],
              [0.0, -1.0],
            ],
          },
          method: 'Radau',
        );

        final arkStiff = solveArkode(
          t0: 0.0,
          y0: [1.0, 1.0],
          tEval: tEvalStiff,
          mode: ArkodeMode.implicit,
          rtol: 1e-10,
          atol: 1e-12,
          maxSteps: 10000,
          fImplicit: (t, y, ydot) {
            ydot[0] = -1000.0 * y[0] + y[1];
            ydot[1] = -y[1];
          },
        );
        expectCloseTrajectory(
          arkStiff.y,
          refStiff.y,
          times: tEvalStiff,
          rtol: 1e-6,
          atol: 1e-9,
          reason: 'ARKODE implicit vs SciPy Radau stiff linear_system',
        );
      },
    );
  });
}
