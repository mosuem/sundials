// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

@Tags(['tier3'])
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

  group('Tier 3: IDA pairwise linear-solver, Jacobian, and calcIc matrix', () {
    // Coupled 3-variable index-1 linear DAE chain with tridiagonal Jacobian:
    //   F0 = y0' + 1.0*y0 - 0.5*y1             = 0
    //   F1 = y1' - 0.5*y0 + 2.0*y1 - y2        = 0
    //   F2 = y2  - 0.5*y1 - 1.0                = 0   (algebraic constraint)
    //
    // Eliminating y2 = 0.5*y1 + 1.0 yields the 2-variable linear ODE:
    //   y0' = -1.0*y0 + 0.5*y1
    //   y1' =  0.5*y0 - 1.5*y1 + 1.0
    // which matches oracle.py's `linear_system` with A = [[-1, 0.5], [0.5, -1.5]]
    // and b = [0, 1].
    const tEval = [0.25, 0.75, 1.5, 3.0, 5.0];
    const consistentY0 = [1.0, 0.5, 1.25];
    const consistentYp0 = [-0.75, 0.75, 0.375];
    const perturbedY0 = [1.0, 0.5, 5.0];
    const perturbedYp0 = [0.0, 0.0, 0.0];
    final variableIds = Float64List.fromList([1.0, 1.0, 0.0]);

    void chainRes(double t, Float64List y, Float64List yp, Float64List r) {
      r[0] = yp[0] + y[0] - 0.5 * y[1];
      r[1] = yp[1] - 0.5 * y[0] + 2.0 * y[1] - y[2];
      r[2] = y[2] - 0.5 * y[1] - 1.0;
    }

    void chainDenseJac(
      double t,
      double cj,
      Float64List y,
      Float64List yp,
      Float64List r,
      DenseJacobianView jac,
    ) {
      jac.zero();
      jac.set(0, 0, 1.0 + cj);
      jac.set(0, 1, -0.5);
      jac.set(1, 0, -0.5);
      jac.set(1, 1, 2.0 + cj);
      jac.set(1, 2, -1.0);
      jac.set(2, 1, -0.5);
      jac.set(2, 2, 1.0);
    }

    void chainBandJac(
      double t,
      double cj,
      Float64List y,
      Float64List yp,
      Float64List r,
      BandJacobianView jac,
    ) {
      jac.zero();
      jac.set(0, 0, 1.0 + cj);
      jac.set(0, 1, -0.5);
      jac.set(1, 0, -0.5);
      jac.set(1, 1, 2.0 + cj);
      jac.set(1, 2, -1.0);
      jac.set(2, 1, -0.5);
      jac.set(2, 2, 1.0);
    }

    test('all direct and Krylov linear solvers with FD/analytical Jacobians '
        'and with/without calcIc satisfy constraint < 1e-9, agree < 1e-5, '
        'and match SciPy', () async {
      final variants =
          <
            ({
              String label,
              LinearSolverConfig linearSolver,
              DaeDenseJacFn? denseJac,
              DaeBandJacFn? bandJac,
            })
          >[
            (
              label: 'Dense FD',
              linearSolver: const DenseLinearSolver(),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'Dense Analytical',
              linearSolver: const DenseLinearSolver(),
              denseJac: chainDenseJac,
              bandJac: null,
            ),
            (
              label: 'Band(1,1) FD',
              linearSolver: const BandLinearSolver(
                upperBandwidth: 1,
                lowerBandwidth: 1,
              ),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'Band(1,1) Analytical',
              linearSolver: const BandLinearSolver(
                upperBandwidth: 1,
                lowerBandwidth: 1,
              ),
              denseJac: null,
              bandJac: chainBandJac,
            ),
            (
              label: 'SPGMR',
              linearSolver: const SpgmrLinearSolver(maxKrylovDim: 10),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'SPFGMR',
              linearSolver: const SpfgmrLinearSolver(maxKrylovDim: 10),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'SPBCGS',
              linearSolver: const SpbcgsLinearSolver(maxKrylovDim: 10),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'SPTFQMR',
              linearSolver: const SptfqmrLinearSolver(maxKrylovDim: 10),
              denseJac: null,
              bandJac: null,
            ),
          ];

      final reference = solveDae(
        t0: 0.0,
        y0: consistentY0,
        yp0: consistentYp0,
        tEval: tEval,
        residual: chainRes,
        denseJac: chainDenseJac,
        variableIds: variableIds,
        suppressAlgebraicError: true,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 10000,
      );

      for (final useCalcIc in const [false, true]) {
        for (final variant in variants) {
          final modeLabel = useCalcIc
              ? '${variant.label} + calcIc (perturbed IC)'
              : '${variant.label} (consistent IC)';
          final sol = solveDae(
            t0: 0.0,
            y0: useCalcIc ? perturbedY0 : consistentY0,
            yp0: useCalcIc ? perturbedYp0 : consistentYp0,
            tEval: tEval,
            residual: chainRes,
            linearSolver: variant.linearSolver,
            denseJac: variant.denseJac,
            bandJac: variant.bandJac,
            variableIds: variableIds,
            suppressAlgebraicError: true,
            calcIc: useCalcIc,
            rtol: 1e-9,
            atol: 1e-11,
            maxSteps: 10000,
          );

          // Algebraic constraint satisfaction at every snapshot:
          // |y2 - 0.5*y1 - 1.0| < 1e-9.
          for (var k = 0; k < tEval.length; k++) {
            final algErr = (sol.y[k][2] - 0.5 * sol.y[k][1] - 1.0).abs();
            expect(
              algErr,
              lessThan(1e-9),
              reason: 'IDA $modeLabel algebraic constraint at t=${tEval[k]}',
            );
          }

          // Cross-variant agreement < 1e-5.
          expectCloseTrajectory(
            sol.y,
            reference.y,
            times: tEval,
            rtol: 1e-5,
            atol: 1e-5,
            reason: 'IDA $modeLabel vs Dense Analytical reference',
          );
        }
      }

      final client = oracle;
      if (client != null) {
        final refOde = await client.solveIvp(
          system: 'linear_system',
          y0: const [1.0, 0.5],
          tEval: tEval,
          params: {
            'A': [
              [-1.0, 0.5],
              [0.5, -1.5],
            ],
            'b': [0.0, 1.0],
          },
          method: 'DOP853',
          rtol: 1e-11,
          atol: 1e-13,
        );
        final refDae = <Float64List>[
          for (final row in refOde.y)
            Float64List.fromList([row[0], row[1], 0.5 * row[1] + 1.0]),
        ];

        expectCloseTrajectory(
          reference.y,
          refDae,
          times: tEval,
          rtol: 1e-6,
          atol: 1e-8,
          reason: 'IDA coupled 3-variable DAE vs SciPy linear_system',
        );
      }
    });
  });

  group('Tier 3: KINSOL pairwise matrix on circle_parabola', () {
    // System F(x, y) = 0:
    //   F0 = x^2 + y^2 - 4 = 0
    //   F1 = y - x^2       = 0
    // Positive root: y* = (-1 + sqrt(17)) / 2, x* = sqrt(y*).
    final exactY = (-1.0 + math.sqrt(17.0)) / 2.0;
    final exactX = math.sqrt(exactY);
    final exactRoot = Float64List.fromList([exactX, exactY]);

    void circleParabolaSys(Float64List u, Float64List f) {
      final x = u[0];
      final y = u[1];
      f[0] = x * x + y * y - 4.0;
      f[1] = y - x * x;
    }

    void circleParabolaDenseJac(
      Float64List u,
      Float64List fu,
      DenseJacobianView jac,
    ) {
      jac.set(0, 0, 2.0 * u[0]);
      jac.set(0, 1, 2.0 * u[1]);
      jac.set(1, 0, -2.0 * u[0]);
      jac.set(1, 1, 1.0);
    }

    void circleParabolaBandJac(
      Float64List u,
      Float64List fu,
      BandJacobianView jac,
    ) {
      jac.set(0, 0, 2.0 * u[0]);
      jac.set(0, 1, 2.0 * u[1]);
      jac.set(1, 0, -2.0 * u[0]);
      jac.set(1, 1, 1.0);
    }

    // Constant linear operator L = J(u0) for Picard splitting F(u) = L*u - N(u)
    // so Anderson acceleration combines iterates of a fixed contraction map.
    void circleParabolaPicardDenseL(
      Float64List u,
      Float64List fu,
      DenseJacobianView jac,
    ) {
      jac.set(0, 0, 2.0);
      jac.set(0, 1, 2.0);
      jac.set(1, 0, -2.0);
      jac.set(1, 1, 1.0);
    }

    void circleParabolaPicardBandL(
      Float64List u,
      Float64List fu,
      BandJacobianView jac,
    ) {
      jac.set(0, 0, 2.0);
      jac.set(0, 1, 2.0);
      jac.set(1, 0, -2.0);
      jac.set(1, 1, 1.0);
    }

    // Contractive fixed-point reformulation u = G(u) with identical root:
    //   x = sqrt(y)
    //   y = (4 + y) / (2 + x^2)   <=>  y*(2 + y) = 4 + y  <=>  y^2 + y = 4.
    // Spectral radius of J_G at (x*, y*) is sqrt(0.44) ~ 0.66 < 1.
    void circleParabolaFixedPoint(Float64List u, Float64List g) {
      final x = u[0];
      final y = u[1];
      g[0] = math.sqrt(y.clamp(1e-6, 1e6));
      g[1] = (4.0 + y) / (2.0 + x * x);
    }

    double unscaledResidualNorm(Float64List u) {
      final f = Float64List(2);
      circleParabolaSys(u, f);
      return l2Norm(f);
    }

    test('newton, lineSearch, picard, and fixedPoint agree across linear '
        'solvers, Anderson depths, damping, scaling, and SciPy', () async {
      final linearSolvers =
          <
            ({
              String label,
              LinearSolverConfig config,
              NonlinearDenseJacFn? denseJac,
              NonlinearBandJacFn? bandJac,
            })
          >[
            (
              label: 'Dense FD',
              config: const DenseLinearSolver(),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'Dense Analytical',
              config: const DenseLinearSolver(),
              denseJac: circleParabolaDenseJac,
              bandJac: null,
            ),
            (
              label: 'Band(1,1) FD',
              config: const BandLinearSolver(
                upperBandwidth: 1,
                lowerBandwidth: 1,
              ),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'Band(1,1) Analytical',
              config: const BandLinearSolver(
                upperBandwidth: 1,
                lowerBandwidth: 1,
              ),
              denseJac: null,
              bandJac: circleParabolaBandJac,
            ),
            (
              label: 'SPGMR',
              config: const SpgmrLinearSolver(maxKrylovDim: 5),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'SPFGMR',
              config: const SpfgmrLinearSolver(maxKrylovDim: 5),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'SPBCGS',
              config: const SpbcgsLinearSolver(maxKrylovDim: 5),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'SPTFQMR',
              config: const SptfqmrLinearSolver(maxKrylovDim: 5),
              denseJac: null,
              bandJac: null,
            ),
          ];

      final scalings =
          <({String label, List<double>? uScale, List<double>? fScale})>[
            (label: 'unit scaling', uScale: null, fScale: null),
            (
              label: 'diagonal scaling',
              uScale: const [0.5, 2.0],
              fScale: const [2.0, 0.5],
            ),
          ];

      final newtonStrategies = <({String label, KinsolStrategy strategy})>[
        (label: 'newton', strategy: KinsolStrategy.newton),
        (label: 'lineSearch', strategy: KinsolStrategy.lineSearch),
      ];

      final solutions = <String, Float64List>{};

      for (final strat in newtonStrategies) {
        for (final ls in linearSolvers) {
          for (final scaling in scalings) {
            final label = '${strat.label} | ${ls.label} | ${scaling.label}';
            final sol = solveNonlinear(
              initialGuess: const [1.0, 1.0],
              system: circleParabolaSys,
              strategy: strat.strategy,
              linearSolver: ls.config,
              denseJac: ls.denseJac,
              bandJac: ls.bandJac,
              funcNormTol: 1e-12,
              scaledStepTol: 1e-12,
              maxIterations: 200,
              uScale: scaling.uScale,
              fScale: scaling.fScale,
            );

            expect(
              unscaledResidualNorm(sol.u),
              lessThan(1e-9),
              reason: 'circle_parabola residual for $label',
            );
            expectCloseVector(
              sol.u,
              exactRoot,
              rtol: 1e-9,
              atol: 1e-9,
              reason: 'circle_parabola exact root for $label',
            );
            solutions[label] = sol.u;
          }
        }
      }

      // KIN_PICARD requires an explicit linear-operator Jacobian callback L
      // (dense or banded); for n=2, valid Anderson subspace depths satisfy
      // maa <= n (0 and 2). (Higher depths 3 and 5 are exercised on n=15
      // bratu_1d below.)
      final picardLinearSolvers =
          <
            ({
              String label,
              LinearSolverConfig config,
              NonlinearDenseJacFn? denseJac,
              NonlinearBandJacFn? bandJac,
            })
          >[
            (
              label: 'Dense L',
              config: const DenseLinearSolver(),
              denseJac: circleParabolaPicardDenseL,
              bandJac: null,
            ),
            (
              label: 'Band(1,1) L',
              config: const BandLinearSolver(
                upperBandwidth: 1,
                lowerBandwidth: 1,
              ),
              denseJac: null,
              bandJac: circleParabolaPicardBandL,
            ),
          ];

      for (final ls in picardLinearSolvers) {
        for (final scaling in scalings) {
          final itersByDepth = <int, int>{};
          for (final maa in const [0, 2]) {
            final label = 'picard(maa=$maa) | ${ls.label} | ${scaling.label}';
            final sol = solveNonlinear(
              initialGuess: const [1.0, 1.0],
              system: circleParabolaSys,
              strategy: KinsolStrategy.picard,
              linearSolver: ls.config,
              denseJac: ls.denseJac,
              bandJac: ls.bandJac,
              andersonDepth: maa,
              funcNormTol: 1e-12,
              scaledStepTol: 1e-12,
              maxIterations: 200,
              uScale: scaling.uScale,
              fScale: scaling.fScale,
            );

            expect(
              unscaledResidualNorm(sol.u),
              lessThan(1e-9),
              reason: 'circle_parabola residual for $label',
            );
            expectCloseVector(
              sol.u,
              exactRoot,
              rtol: 1e-9,
              atol: 1e-9,
              reason: 'circle_parabola exact root for $label',
            );
            itersByDepth[maa] = sol.stats.numNonlinSolvIters;
            solutions[label] = sol.u;
          }
          expect(
            itersByDepth[2]!,
            lessThan(itersByDepth[0]!),
            reason:
                'Anderson acceleration (maa=2) should reduce Picard '
                'iterations vs maa=0 for ${ls.label} | ${scaling.label}',
          );
        }
      }

      // Fixed-point strategy with Anderson depths 0, 1, 2 (<= n=2), damping,
      // and scaling.
      for (final maa in const [0, 1, 2]) {
        for (final damping in const [0.8, 1.0]) {
          for (final scaling in scalings) {
            final label =
                'fixedPoint(maa=$maa, beta=$damping) | ${scaling.label}';
            final sol = solveNonlinear(
              initialGuess: const [1.0, 1.0],
              system: circleParabolaFixedPoint,
              strategy: KinsolStrategy.fixedPoint,
              andersonDepth: maa,
              damping: damping,
              funcNormTol: 1e-12,
              maxIterations: 300,
              uScale: scaling.uScale,
              fScale: scaling.fScale,
            );

            expect(
              unscaledResidualNorm(sol.u),
              lessThan(1e-9),
              reason: 'circle_parabola residual for $label',
            );
            expectCloseVector(
              sol.u,
              exactRoot,
              rtol: 1e-9,
              atol: 1e-9,
              reason: 'circle_parabola exact root for $label',
            );
            solutions[label] = sol.u;
          }
        }
      }

      // Cross-check agreement across every solution in the matrix.
      final baseline = solutions.values.first;
      for (final entry in solutions.entries) {
        expectCloseVector(
          entry.value,
          baseline,
          rtol: 1e-8,
          atol: 1e-9,
          reason: 'circle_parabola matrix parity (${entry.key})',
        );
      }

      final client = oracle;
      if (client != null) {
        final ref = await client.solveRoot(system: 'circle_parabola');
        expect(ref.success, isTrue);
        expectCloseVector(
          baseline,
          ref.u,
          rtol: 1e-9,
          atol: 1e-10,
          reason: 'KINSOL vs SciPy circle_parabola',
        );
      }
    });
  });

  group('Tier 3: KINSOL pairwise matrix on bratu_1d (n=15, lambda=1.0)', () {
    const n = 15;
    const lambda = 1.0;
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

    // Constant discrete Laplacian L for Picard splitting L*u + lambda*exp(u) = 0.
    void bratuLinearDenseJac(
      Float64List u,
      Float64List fu,
      DenseJacobianView jac,
    ) {
      jac.zero();
      for (var i = 0; i < n; i++) {
        jac.set(i, i, -2.0 * invH2);
        if (i > 0) {
          jac.set(i, i - 1, invH2);
        }
        if (i + 1 < n) {
          jac.set(i, i + 1, invH2);
        }
      }
    }

    void bratuLinearBandJac(
      Float64List u,
      Float64List fu,
      BandJacobianView jac,
    ) {
      jac.zero();
      for (var i = 0; i < n; i++) {
        jac.set(i, i, -2.0 * invH2);
        if (i > 0) {
          jac.set(i, i - 1, invH2);
        }
        if (i + 1 < n) {
          jac.set(i, i + 1, invH2);
        }
      }
    }

    // Jacobi fixed-point contraction for bratu_1d:
    //   u[i] = 0.5 * (u[i-1] + u[i+1] + h^2 * lambda * exp(u[i])).
    void bratuFixedPoint(Float64List u, Float64List g) {
      for (var i = 0; i < n; i++) {
        final left = i > 0 ? u[i - 1] : 0.0;
        final right = i + 1 < n ? u[i + 1] : 0.0;
        g[i] = 0.5 * (left + right + h * h * lambda * math.exp(u[i]));
      }
    }

    double unscaledBratuResidualNorm(Float64List u) {
      final f = Float64List(n);
      bratuSys(u, f);
      return l2Norm(f);
    }

    test('newton, lineSearch, picard, and fixedPoint agree across dense, '
        'band(1,1), all 4 Krylov solvers, Anderson depths, damping, scaling, '
        'and SciPy', () async {
      final linearSolvers =
          <
            ({
              String label,
              LinearSolverConfig config,
              NonlinearDenseJacFn? denseJac,
              NonlinearBandJacFn? bandJac,
            })
          >[
            (
              label: 'Dense FD',
              config: const DenseLinearSolver(),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'Dense Analytical',
              config: const DenseLinearSolver(),
              denseJac: bratuDenseJac,
              bandJac: null,
            ),
            (
              label: 'Band(1,1) FD',
              config: const BandLinearSolver(
                upperBandwidth: 1,
                lowerBandwidth: 1,
              ),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'Band(1,1) Analytical',
              config: const BandLinearSolver(
                upperBandwidth: 1,
                lowerBandwidth: 1,
              ),
              denseJac: null,
              bandJac: bratuBandJac,
            ),
            (
              label: 'SPGMR',
              config: const SpgmrLinearSolver(maxKrylovDim: 20),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'SPFGMR',
              config: const SpfgmrLinearSolver(maxKrylovDim: 20),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'SPBCGS',
              config: const SpbcgsLinearSolver(maxKrylovDim: 20),
              denseJac: null,
              bandJac: null,
            ),
            (
              label: 'SPTFQMR',
              config: const SptfqmrLinearSolver(maxKrylovDim: 20),
              denseJac: null,
              bandJac: null,
            ),
          ];

      final diagUScale = List<double>.generate(n, (i) => 0.5 + 0.1 * i);
      final diagFScale = List<double>.generate(n, (i) => 2.0 / (1.0 + 0.1 * i));
      final scalings =
          <({String label, List<double>? uScale, List<double>? fScale})>[
            (label: 'unit scaling', uScale: null, fScale: null),
            (label: 'diagonal scaling', uScale: diagUScale, fScale: diagFScale),
          ];

      final newtonStrategies = <({String label, KinsolStrategy strategy})>[
        (label: 'newton', strategy: KinsolStrategy.newton),
        (label: 'lineSearch', strategy: KinsolStrategy.lineSearch),
      ];

      final solutions = <String, Float64List>{};

      for (final strat in newtonStrategies) {
        for (final ls in linearSolvers) {
          for (final scaling in scalings) {
            final label = '${strat.label} | ${ls.label} | ${scaling.label}';
            final sol = solveNonlinear(
              initialGuess: u0,
              system: bratuSys,
              strategy: strat.strategy,
              linearSolver: ls.config,
              denseJac: ls.denseJac,
              bandJac: ls.bandJac,
              funcNormTol: 1e-11,
              scaledStepTol: 1e-12,
              maxIterations: 200,
              uScale: scaling.uScale,
              fScale: scaling.fScale,
            );

            expect(
              unscaledBratuResidualNorm(sol.u),
              lessThan(1e-9),
              reason: 'bratu_1d residual for $label',
            );
            solutions[label] = sol.u;
          }
        }
      }

      // KIN_PICARD with constant discrete Laplacian L (dense and banded) for
      // Anderson depths 0 and 3 across both scaling configurations.
      final picardLinearSolvers =
          <
            ({
              String label,
              LinearSolverConfig config,
              NonlinearDenseJacFn? denseJac,
              NonlinearBandJacFn? bandJac,
            })
          >[
            (
              label: 'Dense L',
              config: const DenseLinearSolver(),
              denseJac: bratuLinearDenseJac,
              bandJac: null,
            ),
            (
              label: 'Band(1,1) L',
              config: const BandLinearSolver(
                upperBandwidth: 1,
                lowerBandwidth: 1,
              ),
              denseJac: null,
              bandJac: bratuLinearBandJac,
            ),
          ];

      for (final maa in const [0, 3]) {
        for (final ls in picardLinearSolvers) {
          for (final scaling in scalings) {
            final label = 'picard(maa=$maa) | ${ls.label} | ${scaling.label}';
            final sol = solveNonlinear(
              initialGuess: u0,
              system: bratuSys,
              strategy: KinsolStrategy.picard,
              linearSolver: ls.config,
              denseJac: ls.denseJac,
              bandJac: ls.bandJac,
              andersonDepth: maa,
              funcNormTol: 1e-11,
              scaledStepTol: 1e-12,
              maxIterations: 200,
              uScale: scaling.uScale,
              fScale: scaling.fScale,
            );

            expect(
              unscaledBratuResidualNorm(sol.u),
              lessThan(1e-9),
              reason: 'bratu_1d residual for $label',
            );
            solutions[label] = sol.u;
          }
        }
      }

      // Fixed-point strategy with Anderson depths 0, 2, 5, damping, and scaling.
      // Because ||F(u)|| = (2/h^2) * ||G(u) - u|| = 512 * ||G(u) - u||,
      // funcNormTol = 1e-13 guarantees unscaled ||F(u)|| < 1e-9.
      for (final maa in const [0, 2, 5]) {
        for (final damping in const [0.85, 1.0]) {
          for (final scaling in scalings) {
            final label =
                'fixedPoint(maa=$maa, beta=$damping) | ${scaling.label}';
            final sol = solveNonlinear(
              initialGuess: u0,
              system: bratuFixedPoint,
              strategy: KinsolStrategy.fixedPoint,
              andersonDepth: maa,
              damping: damping,
              funcNormTol: 1e-13,
              maxIterations: 2000,
              uScale: scaling.uScale,
              fScale: scaling.fScale,
            );

            expect(
              unscaledBratuResidualNorm(sol.u),
              lessThan(1e-9),
              reason: 'bratu_1d residual for $label',
            );
            solutions[label] = sol.u;
          }
        }
      }

      // Cross-check agreement across every combination in the matrix.
      final baseline = solutions.values.first;
      for (final entry in solutions.entries) {
        expectCloseVector(
          entry.value,
          baseline,
          rtol: 1e-8,
          atol: 1e-9,
          reason: 'bratu_1d matrix parity (${entry.key})',
        );
      }

      final client = oracle;
      if (client != null) {
        final ref = await client.solveRoot(
          system: 'bratu_1d',
          params: {'n': n, 'lambda': lambda},
        );
        expect(ref.success, isTrue);
        expectCloseVector(
          baseline,
          ref.u,
          rtol: 1e-9,
          atol: 1e-10,
          reason: 'KINSOL vs SciPy bratu_1d',
        );
      }
    });
  });
}
