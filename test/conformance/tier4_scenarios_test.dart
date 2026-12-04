// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

@Tags(['tier4'])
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

  group('Tier 4: Stiff Van der Pol (mu=1000) limit-cycle period detection', () {
    test(
      'rootfinding accurately measures stiff relaxation-oscillation period',
      () async {
        const mu = 1000.0;
        const y0 = [2.0, 0.0];
        const tEval = [1000.0, 2000.0, 3000.0, 5000.0];

        void vdpRhs(double t, Float64List y, Float64List ydot) {
          final y0v = y[0];
          final y1v = y[1];
          ydot[0] = y1v;
          ydot[1] = mu * (1.0 - y0v * y0v) * y1v - y0v;
        }

        void vdpJac(
          double t,
          Float64List y,
          Float64List fy,
          DenseJacobianView jac,
        ) {
          final y0v = y[0];
          final y1v = y[1];
          jac.set(0, 0, 0.0);
          jac.set(0, 1, 1.0);
          jac.set(1, 0, -2.0 * mu * y0v * y1v - 1.0);
          jac.set(1, 1, mu * (1.0 - y0v * y0v));
        }

        final sol = solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          method: CvodeMethod.bdf,
          rtol: 1e-8,
          atol: 1e-10,
          maxSteps: 50000,
          rhs: vdpRhs,
          denseJac: vdpJac,
          rootCount: 1,
          rootFn: (t, y, gout) => gout[0] = y[0],
        );

        // Extract upward zero crossings of y[0] (rootsFound[0] == +1).
        final upwardTimes = <double>[
          for (final ev in sol.events)
            if (ev.rootsFound[0] == 1) ev.t,
        ];

        // At every detected root event, |y[0]| must be tiny.
        for (final ev in sol.events) {
          expect(ev.y[0].abs(), lessThan(1e-6));
        }

        expect(upwardTimes.length, greaterThanOrEqualTo(3));
        final period1 = upwardTimes[1] - upwardTimes[0];
        final period2 = upwardTimes[2] - upwardTimes[1];

        // Asymptotic Hairer-Wanner period for mu=1000 is ~1614.7.
        expect(period1, inInclusiveRange(1610.0, 1620.0));
        expect(period2, inInclusiveRange(1610.0, 1620.0));
        expectCloseScalar(
          period2,
          period1,
          rtol: 1e-4,
          atol: 1e-2,
          reason: 'Consecutive Van der Pol mu=1000 limit-cycle periods',
        );

        final client = oracle;
        if (client != null) {
          final ref = await client.solveIvp(
            system: 'van_der_pol',
            y0: y0,
            tEval: [1000.0, 2000.0, 3000.0],
            params: {'mu': mu},
            method: 'Radau',
            rtol: 1e-9,
            atol: 1e-11,
          );
          expectCloseTrajectory(
            sol.y.sublist(0, 3),
            ref.y,
            times: [1000.0, 2000.0, 3000.0],
            rtol: 1e-3,
            atol: 1e-4,
            reason: 'CVODE vs SciPy Radau Van der Pol mu=1000',
          );
        }
      },
    );
  });

  group('Tier 4: Lorenz attractor short-horizon accuracy', () {
    test(
      'CVODE Adams/BDF and ARKODE explicit agree tightly and match SciPy DOP853',
      () async {
        const sigma = 10.0;
        const rho = 28.0;
        const beta = 8.0 / 3.0;
        const y0 = [1.0, 1.0, 1.0];
        const tEval = [1.0, 2.0, 5.0, 10.0];

        void lorenzRhs(double t, Float64List y, Float64List ydot) {
          final x = y[0];
          final y1 = y[1];
          final z = y[2];
          ydot[0] = sigma * (y1 - x);
          ydot[1] = x * (rho - z) - y1;
          ydot[2] = x * y1 - beta * z;
        }

        final cvAdams = solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          method: CvodeMethod.adams,
          rtol: 1e-11,
          atol: 1e-13,
          maxSteps: 50000,
          rhs: lorenzRhs,
        );
        final cvBdf = solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          method: CvodeMethod.bdf,
          rtol: 1e-11,
          atol: 1e-13,
          maxSteps: 50000,
          rhs: lorenzRhs,
        );
        final arkExp = solveArkode(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          mode: ArkodeMode.explicit,
          rtol: 1e-11,
          atol: 1e-13,
          maxSteps: 50000,
          fExplicit: lorenzRhs,
        );

        expectCloseTrajectory(
          cvBdf.y,
          cvAdams.y,
          times: tEval,
          rtol: 1e-5,
          atol: 1e-5,
          reason: 'CVODE BDF vs Adams on Lorenz [0, 10]',
        );
        expectCloseTrajectory(
          arkExp.y,
          cvAdams.y,
          times: tEval,
          rtol: 1e-5,
          atol: 1e-5,
          reason: 'ARKODE explicit vs CVODE Adams on Lorenz [0, 10]',
        );

        final client = oracle;
        if (client != null) {
          final ref = await client.solveIvp(
            system: 'lorenz',
            y0: y0,
            tEval: tEval,
            params: {'sigma': sigma, 'rho': rho, 'beta': beta},
            method: 'DOP853',
            rtol: 1e-12,
            atol: 1e-14,
          );
          expectCloseTrajectory(
            cvAdams.y,
            ref.y,
            times: tEval,
            rtol: 1e-5,
            atol: 1e-5,
            reason: 'CVODE Adams vs SciPy DOP853 on Lorenz [0, 10]',
          );
          expectCloseTrajectory(
            arkExp.y,
            ref.y,
            times: tEval,
            rtol: 1e-5,
            atol: 1e-5,
            reason: 'ARKODE explicit vs SciPy DOP853 on Lorenz [0, 10]',
          );
        }
      },
    );
  });

  group('Tier 4: Robertson long-horizon t=1e5 mass conservation', () {
    test(
      'CVODE ODE and IDA DAE preserve mass across 6 decades and match SciPy',
      () async {
        const tEval = [0.4, 4.0, 40.0, 400.0, 4000.0, 40000.0, 100000.0];

        final cvSol = solveOde(
          t0: 0.0,
          y0: [1.0, 0.0, 0.0],
          tEval: tEval,
          method: CvodeMethod.bdf,
          rtol: 1e-8,
          atolVector: [1e-10, 1e-14, 1e-10],
          maxSteps: 20000,
          rhs: (t, y, ydot) {
            final y0 = y[0];
            final y1 = y[1];
            final y2 = y[2];
            ydot[0] = -0.04 * y0 + 1.0e4 * y1 * y2;
            ydot[1] = 0.04 * y0 - 1.0e4 * y1 * y2 - 3.0e7 * y1 * y1;
            ydot[2] = 3.0e7 * y1 * y1;
          },
          denseJac: (t, y, fy, jac) {
            final y1 = y[1];
            final y2 = y[2];
            jac.set(0, 0, -0.04);
            jac.set(0, 1, 1.0e4 * y2);
            jac.set(0, 2, 1.0e4 * y1);
            jac.set(1, 0, 0.04);
            jac.set(1, 1, -1.0e4 * y2 - 6.0e7 * y1);
            jac.set(1, 2, -1.0e4 * y1);
            jac.set(2, 0, 0.0);
            jac.set(2, 1, 6.0e7 * y1);
            jac.set(2, 2, 0.0);
          },
        );

        final idaSol = solveDae(
          t0: 0.0,
          y0: [1.0, 0.0, 0.0],
          yp0: [0.0, 0.0, 0.0],
          tEval: tEval,
          rtol: 1e-8,
          atolVector: [1e-10, 1e-14, 1e-10],
          variableIds: Float64List.fromList([1.0, 1.0, 0.0]),
          suppressAlgebraicError: true,
          calcIc: true,
          maxSteps: 20000,
          residual: (t, y, yp, r) {
            final y0 = y[0];
            final y1 = y[1];
            final y2 = y[2];
            r[0] = yp[0] + 0.04 * y0 - 1.0e4 * y1 * y2;
            r[1] = yp[1] - 0.04 * y0 + 1.0e4 * y1 * y2 + 3.0e7 * y1 * y1;
            r[2] = y0 + y1 + y2 - 1.0;
          },
          denseJac: (t, cj, y, yp, r, jac) {
            final y1 = y[1];
            final y2 = y[2];
            jac.set(0, 0, 0.04 + cj);
            jac.set(0, 1, -1.0e4 * y2);
            jac.set(0, 2, -1.0e4 * y1);
            jac.set(1, 0, -0.04);
            jac.set(1, 1, 1.0e4 * y2 + 6.0e7 * y1 + cj);
            jac.set(1, 2, 1.0e4 * y1);
            jac.set(2, 0, 1.0);
            jac.set(2, 1, 1.0);
            jac.set(2, 2, 1.0);
          },
        );

        for (var k = 0; k < tEval.length; k++) {
          final cvMass = cvSol.y[k][0] + cvSol.y[k][1] + cvSol.y[k][2];
          final idaMass = idaSol.y[k][0] + idaSol.y[k][1] + idaSol.y[k][2];
          expectCloseScalar(
            cvMass,
            1.0,
            rtol: 0.0,
            atol: 1e-11,
            reason: 'CVODE Robertson mass conservation at t=${tEval[k]}',
          );
          expectCloseScalar(
            idaMass,
            1.0,
            rtol: 0.0,
            atol: 1e-12,
            reason: 'IDA Robertson mass conservation at t=${tEval[k]}',
          );
        }

        expectCloseTrajectory(
          idaSol.y,
          cvSol.y,
          times: tEval,
          rtol: 1e-4,
          atol: 1e-8,
          reason: 'IDA vs CVODE on Robertson up to t=1e5',
        );

        final client = oracle;
        if (client != null) {
          final ref = await client.solveIvp(
            system: 'robertson',
            tEval: tEval,
            method: 'Radau',
            rtol: 1e-10,
            atol: [1e-12, 1e-16, 1e-12],
          );
          expectCloseTrajectory(
            cvSol.y,
            ref.y,
            times: tEval,
            rtol: 1e-4,
            atol: 1e-8,
            reason: 'CVODE vs SciPy Radau on Robertson up to t=1e5',
          );
          expectCloseTrajectory(
            idaSol.y,
            ref.y,
            times: tEval,
            rtol: 1e-4,
            atol: 1e-8,
            reason: 'IDA vs SciPy Radau on Robertson up to t=1e5',
          );
        }
      },
    );
  });

  group('Tier 4: 1D Bratu nonlinear BVP across dense, banded, and Krylov', () {
    test('KINSOL dense, banded, and SPGMR solvers agree on 40-point Bratu BVP '
        'and match SciPy', () async {
      const n = 40;
      const lambda = 2.0;
      const h = 1.0 / (n + 1);
      const invH2 = 1.0 / (h * h);
      final u0 = List<double>.filled(n, 0.0);

      void bratuSys(Float64List u, Float64List f) {
        for (var i = 0; i < n; i++) {
          final left = i > 0 ? u[i - 1] : 0.0;
          final right = i + 1 < n ? u[i + 1] : 0.0;
          f[i] = invH2 * (left - 2.0 * u[i] + right) + lambda * math.exp(u[i]);
        }
      }

      void bratuDenseJac(Float64List u, Float64List fu, DenseJacobianView jac) {
        jac.zero();
        for (var i = 0; i < n; i++) {
          jac.set(i, i, -2.0 * invH2 + lambda * math.exp(u[i]));
          if (i > 0) {
            jac.set(i, i - 1, invH2);
          }
          if (i + 1 < n) {
            jac.set(i, i + 1, invH2);
          }
        }
      }

      void bratuBandJac(Float64List u, Float64List fu, BandJacobianView jac) {
        jac.zero();
        for (var i = 0; i < n; i++) {
          jac.set(i, i, -2.0 * invH2 + lambda * math.exp(u[i]));
          if (i > 0) {
            jac.set(i, i - 1, invH2);
          }
          if (i + 1 < n) {
            jac.set(i, i + 1, invH2);
          }
        }
      }

      final solDenseAn = solveNonlinear(
        initialGuess: u0,
        system: bratuSys,
        linearSolver: const DenseLinearSolver(),
        denseJac: bratuDenseJac,
        funcNormTol: 1e-12,
      );

      final solBandAn = solveNonlinear(
        initialGuess: u0,
        system: bratuSys,
        linearSolver: const BandLinearSolver(
          upperBandwidth: 1,
          lowerBandwidth: 1,
        ),
        bandJac: bratuBandJac,
        funcNormTol: 1e-12,
      );

      final solBandFd = solveNonlinear(
        initialGuess: u0,
        system: bratuSys,
        linearSolver: const BandLinearSolver(
          upperBandwidth: 1,
          lowerBandwidth: 1,
        ),
        funcNormTol: 1e-12,
      );

      final solNewtonBand = solveNonlinear(
        initialGuess: u0,
        system: bratuSys,
        strategy: KinsolStrategy.newton,
        linearSolver: const BandLinearSolver(
          upperBandwidth: 1,
          lowerBandwidth: 1,
        ),
        bandJac: bratuBandJac,
        funcNormTol: 1e-12,
      );

      final solKrylov = solveNonlinear(
        initialGuess: u0,
        system: bratuSys,
        linearSolver: const SpgmrLinearSolver(maxKrylovDim: 40),
        funcNormTol: 1e-10,
        maxIterations: 200,
      );

      for (final entry in {
        'Band Analytical': solBandAn,
        'Band FD': solBandFd,
        'Newton Band Analytical': solNewtonBand,
        'SPGMR Krylov': solKrylov,
      }.entries) {
        final checkRes = Float64List(n);
        bratuSys(entry.value.u, checkRes);
        expect(
          l2Norm(checkRes),
          lessThan(1e-8),
          reason: '${entry.key} Bratu residual norm',
        );
        expectCloseVector(
          entry.value.u,
          solDenseAn.u,
          rtol: 1e-7,
          atol: 1e-8,
          reason: '${entry.key} vs Dense Analytical Bratu BVP (n=$n)',
        );
      }

      // Physical symmetry and strict positivity of lower-branch solution.
      for (var i = 0; i < n; i++) {
        expect(solDenseAn.u[i], greaterThan(0.0));
        expectCloseScalar(
          solDenseAn.u[i],
          solDenseAn.u[n - 1 - i],
          rtol: 1e-10,
          atol: 1e-12,
          reason: 'Bratu symmetry at grid point $i',
        );
      }

      final client = oracle;
      if (client != null) {
        final ref = await client.solveRoot(
          system: 'bratu_1d',
          params: {'n': n, 'lambda': lambda},
        );
        expectCloseVector(
          solDenseAn.u,
          ref.u,
          rtol: 1e-9,
          atol: 1e-10,
          reason: 'KINSOL Dense vs SciPy bratu_1d (n=$n, lambda=$lambda)',
        );
        expectCloseVector(
          solBandAn.u,
          ref.u,
          rtol: 1e-9,
          atol: 1e-10,
          reason: 'KINSOL Band vs SciPy bratu_1d (n=$n, lambda=$lambda)',
        );
        expectCloseVector(
          solKrylov.u,
          ref.u,
          rtol: 1e-7,
          atol: 1e-8,
          reason: 'KINSOL SPGMR vs SciPy bratu_1d (n=$n, lambda=$lambda)',
        );
      }
    });
  });
}
