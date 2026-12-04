// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

@Tags(['tier2'])
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sundials_solvers/sundials_solvers.dart';
import 'package:test/test.dart';

import 'helpers/assertions.dart';
import 'helpers/oracle_client.dart';

void _robertsonDaeRes(double t, Float64List y, Float64List yp, Float64List r) {
  final y0 = y[0];
  final y1 = y[1];
  final y2 = y[2];
  r[0] = yp[0] + 0.04 * y0 - 1.0e4 * y1 * y2;
  r[1] = yp[1] - 0.04 * y0 + 1.0e4 * y1 * y2 + 3.0e7 * y1 * y1;
  r[2] = y0 + y1 + y2 - 1.0;
}

void _robertsonDaeJac(
  double t,
  double cj,
  Float64List y,
  Float64List yp,
  Float64List r,
  DenseJacobianView jac,
) {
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
}

void main() {
  OracleClient? oracle;

  setUpAll(() async {
    oracle = await OracleClient.tryStart();
  });

  tearDownAll(() async {
    await oracle?.close();
  });

  group('Tier 2: IDA DAE systems', () {
    test(
      'linear algebraic-differential system matches exact analytical solution',
      () {
        // y0' = -2*y0 + y1, y1 = sin(t) + 0.5*y0 => y0' = -1.5*y0 + sin(t).
        // Exact for y0(0) = 1:
        //   y0(t) = (17/13)*exp(-1.5*t) + (6/13)*sin(t) - (4/13)*cos(t)
        //   y1(t) = sin(t) + 0.5*y0(t)
        const tEval = [0.25, 0.5, 1.0, 2.0, 4.0];

        void res(double t, Float64List y, Float64List yp, Float64List r) {
          r[0] = yp[0] + 2.0 * y[0] - y[1];
          r[1] = y[1] - math.sin(t) - 0.5 * y[0];
        }

        void jac(
          double t,
          double cj,
          Float64List y,
          Float64List yp,
          Float64List r,
          DenseJacobianView j,
        ) {
          j.set(0, 0, 2.0 + cj);
          j.set(0, 1, -1.0);
          j.set(1, 0, -0.5);
          j.set(1, 1, 1.0);
        }

        final exact = [
          for (final t in tEval)
            () {
              final y0 =
                  (17.0 / 13.0) * math.exp(-1.5 * t) +
                  (6.0 / 13.0) * math.sin(t) -
                  (4.0 / 13.0) * math.cos(t);
              final y1 = math.sin(t) + 0.5 * y0;
              return Float64List.fromList([y0, y1]);
            }(),
        ];

        // Start from inconsistent algebraic value y1(0) = 0 and yp0 = [0, 0].
        final solFd = solveDae(
          t0: 0.0,
          y0: [1.0, 0.0],
          yp0: [0.0, 0.0],
          tEval: tEval,
          residual: res,
          variableIds: Float64List.fromList([1.0, 0.0]),
          suppressAlgebraicError: true,
          calcIc: true,
          rtol: 1e-10,
          atol: 1e-12,
        );

        final solAn = solveDae(
          t0: 0.0,
          y0: [1.0, 0.0],
          yp0: [0.0, 0.0],
          tEval: tEval,
          residual: res,
          denseJac: jac,
          variableIds: Float64List.fromList([1.0, 0.0]),
          suppressAlgebraicError: true,
          calcIc: true,
          rtol: 1e-10,
          atol: 1e-12,
        );

        expectCloseTrajectory(
          solFd.y,
          exact,
          times: tEval,
          rtol: 1e-7,
          atol: 1e-9,
          reason: 'IDA linear DAE (FD)',
        );
        expectCloseTrajectory(
          solAn.y,
          exact,
          times: tEval,
          rtol: 1e-7,
          atol: 1e-9,
          reason: 'IDA linear DAE (analytical Jac)',
        );
      },
    );

    test('Robertson index-1 DAE preserves algebraic mass invariant', () {
      const tEval = [0.4, 4.0, 40.0, 400.0];
      final sol = solveDae(
        t0: 0.0,
        y0: [1.0, 0.0, 0.0],
        yp0: [0.0, 0.0, 0.0],
        tEval: tEval,
        residual: _robertsonDaeRes,
        denseJac: _robertsonDaeJac,
        variableIds: Float64List.fromList([1.0, 1.0, 0.0]),
        suppressAlgebraicError: true,
        calcIc: true,
        rtol: 1e-9,
        atolVector: [1e-11, 1e-15, 1e-11],
        maxSteps: 10000,
      );

      for (var k = 0; k < tEval.length; k++) {
        final mass = sol.y[k][0] + sol.y[k][1] + sol.y[k][2];
        expectCloseScalar(
          mass,
          1.0,
          rtol: 0.0,
          atol: 1e-12,
          reason: 'Robertson DAE mass conservation at t=${tEval[k]}',
        );
      }
    });

    test('Robertson IDA DAE matches SciPy Radau ODE oracle', () async {
      final client = oracle;
      if (client == null) {
        markTestSkipped('SciPy oracle unavailable (ORACLE_PYTHON unset)');
        return;
      }

      const tEval = [0.4, 4.0, 40.0, 400.0];
      final ref = await client.solveIvp(
        system: 'robertson',
        tEval: tEval,
        method: 'Radau',
        rtol: 1e-10,
        atol: [1e-12, 1e-16, 1e-12],
      );

      final sol = solveDae(
        t0: 0.0,
        y0: [1.0, 0.0, 0.0],
        yp0: [0.0, 0.0, 0.0],
        tEval: tEval,
        residual: _robertsonDaeRes,
        denseJac: _robertsonDaeJac,
        variableIds: Float64List.fromList([1.0, 1.0, 0.0]),
        suppressAlgebraicError: true,
        calcIc: true,
        rtol: 1e-9,
        atolVector: [1e-11, 1e-15, 1e-11],
        maxSteps: 10000,
      );

      expectCloseTrajectory(
        sol.y,
        ref.y,
        times: tEval,
        rtol: 1e-5,
        atol: 1e-9,
        reason: 'IDA Robertson DAE vs SciPy Radau',
      );
    });
  });

  group('Tier 2: KINSOL nonlinear algebraic systems', () {
    test('scalar_poly (u^3 - 2u - 5 = 0) matches analytical & SciPy', () async {
      final sol = solveNonlinear(
        initialGuess: [2.0],
        system: (u, f) => f[0] = u[0] * u[0] * u[0] - 2.0 * u[0] - 5.0,
        denseJac: (u, fu, jac) => jac.set(0, 0, 3.0 * u[0] * u[0] - 2.0),
        funcNormTol: 1e-13,
      );

      final u = sol.u[0];
      expect((u * u * u - 2.0 * u - 5.0).abs(), lessThan(1e-12));
      expectCloseScalar(u, 2.0945514815423265, rtol: 1e-11, atol: 1e-12);

      final client = oracle;
      if (client != null) {
        final ref = await client.solveRoot(system: 'scalar_poly');
        expectCloseVector(
          sol.u,
          ref.u,
          rtol: 1e-10,
          atol: 1e-11,
          reason: 'KINSOL vs SciPy scalar_poly',
        );
      }
    });

    test('circle_parabola matches exact analytical root & SciPy', () async {
      // x^2 + y^2 - 4 = 0, y - x^2 = 0 => y = (-1 + sqrt(17))/2, x = sqrt(y).
      final exactY = (-1.0 + math.sqrt(17.0)) / 2.0;
      final exactX = math.sqrt(exactY);

      final sol = solveNonlinear(
        initialGuess: [1.0, 1.0],
        system: (u, f) {
          final x = u[0];
          final y = u[1];
          f[0] = x * x + y * y - 4.0;
          f[1] = y - x * x;
        },
        denseJac: (u, fu, jac) {
          jac.set(0, 0, 2.0 * u[0]);
          jac.set(0, 1, 2.0 * u[1]);
          jac.set(1, 0, -2.0 * u[0]);
          jac.set(1, 1, 1.0);
        },
        funcNormTol: 1e-13,
      );

      expectCloseVector(
        sol.u,
        [exactX, exactY],
        rtol: 1e-11,
        atol: 1e-12,
        reason: 'KINSOL circle_parabola analytical',
      );

      final client = oracle;
      if (client != null) {
        final ref = await client.solveRoot(system: 'circle_parabola');
        expectCloseVector(
          sol.u,
          ref.u,
          rtol: 1e-10,
          atol: 1e-11,
          reason: 'KINSOL vs SciPy circle_parabola',
        );
      }
    });

    test(
      'rosenbrock (n=2 and n=6) converges to exact root [1, ..., 1]',
      () async {
        for (final n in [2, 6]) {
          final u0 = <double>[
            for (var i = 0; i < n ~/ 2; i++) ...[-1.2, 1.0],
          ];
          final sol = solveNonlinear(
            initialGuess: u0,
            system: (u, f) {
              for (var i = 0; i < n; i += 2) {
                f[i] = 1.0 - u[i];
                f[i + 1] = 10.0 * (u[i + 1] - u[i] * u[i]);
              }
            },
            denseJac: (u, fu, jac) {
              jac.zero();
              for (var i = 0; i < n; i += 2) {
                jac.set(i, i, -1.0);
                jac.set(i + 1, i, -20.0 * u[i]);
                jac.set(i + 1, i + 1, 10.0);
              }
            },
            strategy: KinsolStrategy.lineSearch,
            funcNormTol: 1e-13,
          );

          expectCloseVector(
            sol.u,
            List<double>.filled(n, 1.0),
            rtol: 1e-10,
            atol: 1e-11,
            reason: 'KINSOL rosenbrock n=$n',
          );

          final client = oracle;
          if (client != null) {
            final ref = await client.solveRoot(
              system: 'rosenbrock',
              params: {'n': n},
            );
            expectCloseVector(
              sol.u,
              ref.u,
              rtol: 1e-10,
              atol: 1e-11,
              reason: 'KINSOL vs SciPy rosenbrock n=$n',
            );
          }
        }
      },
    );

    test(
      'powell_singular converges to zero residual despite singular Jacobian',
      () async {
        final s5 = math.sqrt(5.0);
        final s10 = math.sqrt(10.0);

        void powellSys(Float64List u, Float64List f) {
          final d2 = u[1] - 2.0 * u[2];
          final d3 = u[0] - u[3];
          f[0] = u[0] + 10.0 * u[1];
          f[1] = s5 * (u[2] - u[3]);
          f[2] = d2 * d2;
          f[3] = s10 * d3 * d3;
        }

        final sol = solveNonlinear(
          initialGuess: [3.0, -1.0, 0.0, 1.0],
          system: powellSys,
          denseJac: (u, fu, jac) {
            final d2 = u[1] - 2.0 * u[2];
            final d3 = u[0] - u[3];
            jac.zero();
            jac.set(0, 0, 1.0);
            jac.set(0, 1, 10.0);
            jac.set(1, 2, s5);
            jac.set(1, 3, -s5);
            jac.set(2, 1, 2.0 * d2);
            jac.set(2, 2, -4.0 * d2);
            jac.set(3, 0, 2.0 * s10 * d3);
            jac.set(3, 3, -2.0 * s10 * d3);
          },
          funcNormTol: 1e-12,
          scaledStepTol: 1e-12,
          maxIterations: 200,
        );

        final fAtSol = Float64List(4);
        powellSys(sol.u, fAtSol);
        expect(l2Norm(fAtSol), lessThan(1e-8));
        expectCloseVector(
          sol.u,
          const [0.0, 0.0, 0.0, 0.0],
          rtol: 0.0,
          atol: 1e-3,
          reason: 'KINSOL powell_singular near origin',
        );

        final client = oracle;
        if (client != null) {
          final ref = await client.solveRoot(system: 'powell_singular');
          expect(ref.residualNorm, lessThan(1e-8));
          expectCloseVector(
            sol.u,
            ref.u,
            rtol: 0.0,
            atol: 2e-3,
            reason: 'KINSOL vs SciPy powell_singular',
          );
        }
      },
    );

    test(
      'trig_system (n=5) achieves tiny residual and matches SciPy',
      () async {
        const n = 5;

        void trigSys(Float64List u, Float64List f) {
          var sumCos = 0.0;
          for (var i = 0; i < n; i++) {
            sumCos += math.cos(u[i]);
          }
          for (var i = 0; i < n; i++) {
            final idx = (i + 1).toDouble();
            f[i] = n - sumCos + idx * (1.0 - math.cos(u[i])) - math.sin(u[i]);
          }
        }

        final sol = solveNonlinear(
          initialGuess: List<double>.filled(n, 1.0 / n),
          system: trigSys,
          denseJac: (u, fu, jac) {
            for (var r = 0; r < n; r++) {
              for (var c = 0; c < n; c++) {
                var val = math.sin(u[c]);
                if (r == c) {
                  val += (r + 1) * math.sin(u[r]) - math.cos(u[r]);
                }
                jac.set(r, c, val);
              }
            }
          },
          funcNormTol: 1e-12,
        );

        final resCheck = Float64List(n);
        trigSys(sol.u, resCheck);
        expect(l2Norm(resCheck), lessThan(1e-10));

        final client = oracle;
        if (client != null) {
          final ref = await client.solveRoot(
            system: 'trig_system',
            params: {'n': n},
          );
          // Moré's trigonometric system has multiple roots near 1/n, so
          // line-search Newton and Powell's hybr may converge to different
          // valid roots. Verify SciPy's root has tiny residual too, and check
          // that KINSOL seeded near SciPy's root converges to the exact same
          // root.
          final refRes = Float64List(n);
          trigSys(ref.u, refRes);
          expect(l2Norm(refRes), lessThan(1e-10));

          final seeded = solveNonlinear(
            initialGuess: [for (final v in ref.u) v + 1e-3],
            system: trigSys,
            denseJac: (u, fu, jac) {
              for (var r = 0; r < n; r++) {
                for (var c = 0; c < n; c++) {
                  var val = math.sin(u[c]);
                  if (r == c) {
                    val += (r + 1) * math.sin(u[r]) - math.cos(u[r]);
                  }
                  jac.set(r, c, val);
                }
              }
            },
            funcNormTol: 1e-12,
          );
          expectCloseVector(
            seeded.u,
            ref.u,
            rtol: 1e-8,
            atol: 1e-9,
            reason: 'KINSOL vs SciPy trig_system (same root basin)',
          );
        }
      },
    );

    test(
      'bratu_1d (n=15, lambda=1.0) is symmetric, positive, and matches SciPy',
      () async {
        const n = 15;
        const lambda = 1.0;
        const h = 1.0 / (n + 1);
        const invH2 = 1.0 / (h * h);

        void bratuSys(Float64List u, Float64List f) {
          for (var i = 0; i < n; i++) {
            final left = i > 0 ? u[i - 1] : 0.0;
            final right = i + 1 < n ? u[i + 1] : 0.0;
            f[i] =
                invH2 * (left - 2.0 * u[i] + right) + lambda * math.exp(u[i]);
          }
        }

        final sol = solveNonlinear(
          initialGuess: List<double>.filled(n, 0.0),
          system: bratuSys,
          linearSolver: const BandLinearSolver(
            upperBandwidth: 1,
            lowerBandwidth: 1,
          ),
          bandJac: (u, fu, jac) {
            for (var i = 0; i < n; i++) {
              jac.set(i, i, -2.0 * invH2 + lambda * math.exp(u[i]));
              if (i > 0) {
                jac.set(i, i - 1, invH2);
              }
              if (i + 1 < n) {
                jac.set(i, i + 1, invH2);
              }
            }
          },
          funcNormTol: 1e-12,
        );

        final resCheck = Float64List(n);
        bratuSys(sol.u, resCheck);
        expect(l2Norm(resCheck), lessThan(1e-10));

        // Verify positivity and mirror symmetry u[i] == u[n - 1 - i].
        for (var i = 0; i < n; i++) {
          expect(sol.u[i], greaterThan(0.0));
          expectCloseScalar(
            sol.u[i],
            sol.u[n - 1 - i],
            rtol: 1e-10,
            atol: 1e-12,
            reason: 'bratu_1d symmetry at index $i',
          );
        }

        final client = oracle;
        if (client != null) {
          final ref = await client.solveRoot(
            system: 'bratu_1d',
            params: {'n': n, 'lambda': lambda},
          );
          expectCloseVector(
            sol.u,
            ref.u,
            rtol: 1e-9,
            atol: 1e-10,
            reason: 'KINSOL vs SciPy bratu_1d',
          );
        }
      },
    );
  });
}
