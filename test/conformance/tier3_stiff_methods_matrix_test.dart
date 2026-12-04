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

  group('Tier 3: Stiff Van der Pol (mu=100) solver x linear solver matrix', () {
    const mu = 100.0;
    const y0 = [2.0, 0.0];
    const tEval = [50.0, 100.0, 200.0];

    void vdpRhs(double t, Float64List y, Float64List ydot) {
      final y0v = y[0];
      final y1v = y[1];
      ydot[0] = y1v;
      ydot[1] = mu * (1.0 - y0v * y0v) * y1v - y0v;
    }

    void vdpDenseJac(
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

    void vdpBandJac(
      double t,
      Float64List y,
      Float64List fy,
      BandJacobianView jac,
    ) {
      final y0v = y[0];
      final y1v = y[1];
      jac.set(0, 0, 0.0);
      jac.set(0, 1, 1.0);
      jac.set(1, 0, -2.0 * mu * y0v * y1v - 1.0);
      jac.set(1, 1, mu * (1.0 - y0v * y0v));
    }

    test('CVODE and ARKODE agree across dense, band, all 4 Krylov solvers, '
        'and analytical vs FD Jacobians', () async {
      final cvDenseAn = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        rtol: 1e-8,
        atol: 1e-10,
        maxSteps: 20000,
        rhs: vdpRhs,
        denseJac: vdpDenseJac,
      );

      final cvConfigs = <String, OdeSolution Function()>{
        'CVODE Dense FD': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-8,
          atol: 1e-10,
          maxSteps: 20000,
          rhs: vdpRhs,
        ),
        'CVODE Band FD': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-8,
          atol: 1e-10,
          maxSteps: 20000,
          linearSolver: const BandLinearSolver(
            upperBandwidth: 1,
            lowerBandwidth: 1,
          ),
          rhs: vdpRhs,
        ),
        'CVODE Band Analytical': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-8,
          atol: 1e-10,
          maxSteps: 20000,
          linearSolver: const BandLinearSolver(
            upperBandwidth: 1,
            lowerBandwidth: 1,
          ),
          rhs: vdpRhs,
          bandJac: vdpBandJac,
        ),
        'CVODE SPGMR': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-8,
          atol: 1e-10,
          maxSteps: 20000,
          linearSolver: const SpgmrLinearSolver(maxKrylovDim: 10),
          rhs: vdpRhs,
        ),
        'CVODE SPFGMR': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-8,
          atol: 1e-10,
          maxSteps: 20000,
          linearSolver: const SpfgmrLinearSolver(maxKrylovDim: 10),
          rhs: vdpRhs,
        ),
        'CVODE SPBCGS': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-8,
          atol: 1e-10,
          maxSteps: 20000,
          linearSolver: const SpbcgsLinearSolver(maxKrylovDim: 10),
          rhs: vdpRhs,
        ),
        'CVODE SPTFQMR': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-8,
          atol: 1e-10,
          maxSteps: 20000,
          linearSolver: const SptfqmrLinearSolver(maxKrylovDim: 10),
          rhs: vdpRhs,
        ),
      };

      for (final entry in cvConfigs.entries) {
        final sol = entry.value();
        expectCloseTrajectory(
          sol.y,
          cvDenseAn.y,
          times: tEval,
          rtol: 1e-4,
          atol: 1e-6,
          reason: '${entry.key} vs CVODE Dense Analytical (Van der Pol mu=100)',
        );
      }

      final arkConfigs = <String, ArkodeSolution Function()>{
        'ARKODE Implicit Dense FD': () => solveArkode(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          mode: ArkodeMode.implicit,
          rtol: 1e-8,
          atol: 1e-10,
          maxSteps: 20000,
          fImplicit: vdpRhs,
        ),
        'ARKODE Implicit Dense Analytical': () => solveArkode(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          mode: ArkodeMode.implicit,
          rtol: 1e-8,
          atol: 1e-10,
          maxSteps: 20000,
          fImplicit: vdpRhs,
          denseJac: vdpDenseJac,
        ),
        'ARKODE Implicit SPGMR': () => solveArkode(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          mode: ArkodeMode.implicit,
          rtol: 1e-8,
          atol: 1e-10,
          maxSteps: 20000,
          linearSolver: const SpgmrLinearSolver(maxKrylovDim: 10),
          fImplicit: vdpRhs,
        ),
      };

      for (final entry in arkConfigs.entries) {
        final sol = entry.value();
        expectCloseTrajectory(
          sol.y,
          cvDenseAn.y,
          times: tEval,
          rtol: 1e-4,
          atol: 1e-6,
          reason: '${entry.key} vs CVODE Dense Analytical (Van der Pol mu=100)',
        );
      }

      final client = oracle;
      if (client != null) {
        final ref = await client.solveIvp(
          system: 'van_der_pol',
          y0: y0,
          tEval: tEval,
          params: {'mu': mu},
          method: 'Radau',
          rtol: 1e-10,
          atol: 1e-12,
        );
        expectCloseTrajectory(
          cvDenseAn.y,
          ref.y,
          times: tEval,
          rtol: 1e-4,
          atol: 1e-6,
          reason: 'CVODE Dense Analytical vs SciPy Radau (Van der Pol mu=100)',
        );
      }
    });
  });

  group('Tier 3: 1D Heat Diffusion (banded) linear solver matrix', () {
    const n = 20;
    const alpha = 0.1;
    const h = 1.0 / (n + 1);
    const invH2 = alpha / (h * h);
    const tEval = [0.1, 0.5, 1.0];

    final y0 = List<double>.generate(n, (i) => math.sin(math.pi * (i + 1) * h));

    // Exact semi-discrete eigenvalue for the first sine mode:
    //   lambda_1 = (alpha / h^2) * (2 * cos(pi * h) - 2).
    final lambda1 = invH2 * (2.0 * math.cos(math.pi * h) - 2.0);
    final exactSemiDiscrete = [
      for (final t in tEval)
        Float64List.fromList([
          for (var i = 0; i < n; i++) y0[i] * math.exp(lambda1 * t),
        ]),
    ];

    void heatRhs(double t, Float64List y, Float64List ydot) {
      for (var i = 0; i < n; i++) {
        final left = i > 0 ? y[i - 1] : 0.0;
        final right = i + 1 < n ? y[i + 1] : 0.0;
        ydot[i] = invH2 * (left - 2.0 * y[i] + right);
      }
    }

    void heatBandJac(
      double t,
      Float64List y,
      Float64List fy,
      BandJacobianView jac,
    ) {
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

    test('CVODE and ARKODE match exact semi-discrete mode across dense, band, '
        'all 4 Krylov solvers, and SciPy', () async {
      final cvCases = <String, OdeSolution Function()>{
        'CVODE Dense FD': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-9,
          atol: 1e-11,
          rhs: heatRhs,
        ),
        'CVODE Band FD': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-9,
          atol: 1e-11,
          linearSolver: const BandLinearSolver(
            upperBandwidth: 1,
            lowerBandwidth: 1,
          ),
          rhs: heatRhs,
        ),
        'CVODE Band Analytical': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-9,
          atol: 1e-11,
          linearSolver: const BandLinearSolver(
            upperBandwidth: 1,
            lowerBandwidth: 1,
          ),
          rhs: heatRhs,
          bandJac: heatBandJac,
        ),
        'CVODE SPGMR': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-9,
          atol: 1e-11,
          linearSolver: const SpgmrLinearSolver(maxKrylovDim: 20),
          rhs: heatRhs,
        ),
        'CVODE SPFGMR': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-9,
          atol: 1e-11,
          linearSolver: const SpfgmrLinearSolver(maxKrylovDim: 20),
          rhs: heatRhs,
        ),
        'CVODE SPBCGS': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-9,
          atol: 1e-11,
          linearSolver: const SpbcgsLinearSolver(maxKrylovDim: 20),
          rhs: heatRhs,
        ),
        'CVODE SPTFQMR': () => solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-9,
          atol: 1e-11,
          linearSolver: const SptfqmrLinearSolver(maxKrylovDim: 20),
          rhs: heatRhs,
        ),
      };

      for (final entry in cvCases.entries) {
        final sol = entry.value();
        expectCloseTrajectory(
          sol.y,
          exactSemiDiscrete,
          times: tEval,
          rtol: 1e-6,
          atol: 1e-8,
          reason: '${entry.key} heat_1d vs exact semi-discrete',
        );
      }

      final arkBandAn = solveArkode(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        mode: ArkodeMode.implicit,
        rtol: 1e-9,
        atol: 1e-11,
        linearSolver: const BandLinearSolver(
          upperBandwidth: 1,
          lowerBandwidth: 1,
        ),
        fImplicit: heatRhs,
        bandJac: heatBandJac,
      );
      final arkSpgmr = solveArkode(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        mode: ArkodeMode.implicit,
        rtol: 1e-9,
        atol: 1e-11,
        linearSolver: const SpgmrLinearSolver(maxKrylovDim: 20),
        fImplicit: heatRhs,
      );

      expectCloseTrajectory(
        arkBandAn.y,
        exactSemiDiscrete,
        times: tEval,
        rtol: 1e-6,
        atol: 1e-8,
        reason: 'ARKODE Band Analytical heat_1d',
      );
      expectCloseTrajectory(
        arkSpgmr.y,
        exactSemiDiscrete,
        times: tEval,
        rtol: 1e-6,
        atol: 1e-8,
        reason: 'ARKODE SPGMR heat_1d',
      );

      final client = oracle;
      if (client != null) {
        final ref = await client.solveIvp(
          system: 'heat_1d',
          y0: y0,
          tEval: tEval,
          params: {'alpha': alpha, 'L': 1.0, 'n': n},
          method: 'Radau',
        );
        expectCloseTrajectory(
          arkBandAn.y,
          ref.y,
          times: tEval,
          rtol: 1e-6,
          atol: 1e-8,
          reason: 'ARKODE Band Analytical vs SciPy heat_1d',
        );
      }
    });
  });

  group('Tier 3: 1D Brusselator (IMEX + BDF + Banded + Krylov)', () {
    const nGrid = 10;
    const aParam = 1.0;
    const bParam = 3.0;
    const du = 0.02;
    const dv = 0.02;
    const length = 1.0;
    const h = length / (nGrid + 1);
    const cu = du / (h * h);
    const cv = dv / (h * h);
    const uBc = aParam;
    const vBc = bParam / aParam;
    const tEval = [0.5, 1.5, 3.0];

    final y0 = List<double>.generate(2 * nGrid, (idx) {
      final i = idx ~/ 2;
      if (idx.isEven) {
        final x = (i + 1) * h;
        return aParam + 0.1 * math.sin(math.pi * x / length);
      }
      return vBc;
    });

    void reactionRhs(double t, Float64List y, Float64List ydot) {
      for (var i = 0; i < nGrid; i++) {
        final u = y[2 * i];
        final v = y[2 * i + 1];
        final u2v = u * u * v;
        ydot[2 * i] = aParam + u2v - (bParam + 1.0) * u;
        ydot[2 * i + 1] = bParam * u - u2v;
      }
    }

    void diffusionRhs(double t, Float64List y, Float64List ydot) {
      for (var i = 0; i < nGrid; i++) {
        final uLeft = i > 0 ? y[2 * (i - 1)] : uBc;
        final uRight = i + 1 < nGrid ? y[2 * (i + 1)] : uBc;
        final vLeft = i > 0 ? y[2 * (i - 1) + 1] : vBc;
        final vRight = i + 1 < nGrid ? y[2 * (i + 1) + 1] : vBc;
        ydot[2 * i] = cu * (uLeft - 2.0 * y[2 * i] + uRight);
        ydot[2 * i + 1] = cv * (vLeft - 2.0 * y[2 * i + 1] + vRight);
      }
    }

    void fullRhs(double t, Float64List y, Float64List ydot) {
      for (var i = 0; i < nGrid; i++) {
        final u = y[2 * i];
        final v = y[2 * i + 1];
        final u2v = u * u * v;
        final uLeft = i > 0 ? y[2 * (i - 1)] : uBc;
        final uRight = i + 1 < nGrid ? y[2 * (i + 1)] : uBc;
        final vLeft = i > 0 ? y[2 * (i - 1) + 1] : vBc;
        final vRight = i + 1 < nGrid ? y[2 * (i + 1) + 1] : vBc;
        ydot[2 * i] =
            aParam + u2v - (bParam + 1.0) * u + cu * (uLeft - 2.0 * u + uRight);
        ydot[2 * i + 1] = bParam * u - u2v + cv * (vLeft - 2.0 * v + vRight);
      }
    }

    void fullBandJac(
      double t,
      Float64List y,
      Float64List fy,
      BandJacobianView jac,
    ) {
      jac.zero();
      for (var i = 0; i < nGrid; i++) {
        final iu = 2 * i;
        final iv = 2 * i + 1;
        final u = y[iu];
        final v = y[iv];
        jac.set(iu, iu, 2.0 * u * v - (bParam + 1.0) - 2.0 * cu);
        jac.set(iu, iv, u * u);
        jac.set(iv, iu, bParam - 2.0 * u * v);
        jac.set(iv, iv, -u * u - 2.0 * cv);
        if (i > 0) {
          jac.set(iu, 2 * (i - 1), cu);
          jac.set(iv, 2 * (i - 1) + 1, cv);
        }
        if (i + 1 < nGrid) {
          jac.set(iu, 2 * (i + 1), cu);
          jac.set(iv, 2 * (i + 1) + 1, cv);
        }
      }
    }

    void diffusionBandJac(
      double t,
      Float64List y,
      Float64List fy,
      BandJacobianView jac,
    ) {
      jac.zero();
      for (var i = 0; i < nGrid; i++) {
        final iu = 2 * i;
        final iv = 2 * i + 1;
        jac.set(iu, iu, -2.0 * cu);
        jac.set(iv, iv, -2.0 * cv);
        if (i > 0) {
          jac.set(iu, 2 * (i - 1), cu);
          jac.set(iv, 2 * (i - 1) + 1, cv);
        }
        if (i + 1 < nGrid) {
          jac.set(iu, 2 * (i + 1), cu);
          jac.set(iv, 2 * (i + 1) + 1, cv);
        }
      }
    }

    test('CVODE BDF (dense/band/SPGMR) and ARKODE (implicit + IMEX) agree '
        'with each other and SciPy', () async {
      final cvBandAn = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        rtol: 1e-8,
        atol: 1e-10,
        maxSteps: 10000,
        linearSolver: const BandLinearSolver(
          upperBandwidth: 2,
          lowerBandwidth: 2,
        ),
        rhs: fullRhs,
        bandJac: fullBandJac,
      );

      final cvDenseFd = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        rtol: 1e-8,
        atol: 1e-10,
        maxSteps: 10000,
        rhs: fullRhs,
      );

      final cvSpgmr = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        rtol: 1e-8,
        atol: 1e-10,
        maxSteps: 10000,
        linearSolver: const SpgmrLinearSolver(maxKrylovDim: 20),
        rhs: fullRhs,
      );

      final arkImplicitBand = solveArkode(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        mode: ArkodeMode.implicit,
        rtol: 1e-8,
        atol: 1e-10,
        maxSteps: 10000,
        linearSolver: const BandLinearSolver(
          upperBandwidth: 2,
          lowerBandwidth: 2,
        ),
        fImplicit: fullRhs,
        bandJac: fullBandJac,
      );

      final arkImexBand = solveArkode(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        mode: ArkodeMode.imex,
        rtol: 1e-8,
        atol: 1e-10,
        maxSteps: 10000,
        linearSolver: const BandLinearSolver(
          upperBandwidth: 2,
          lowerBandwidth: 2,
        ),
        fExplicit: reactionRhs,
        fImplicit: diffusionRhs,
        bandJac: diffusionBandJac,
      );

      expectCloseTrajectory(
        cvDenseFd.y,
        cvBandAn.y,
        times: tEval,
        rtol: 1e-5,
        atol: 1e-7,
        reason: 'CVODE Dense FD vs Band Analytical brusselator_1d',
      );
      expectCloseTrajectory(
        cvSpgmr.y,
        cvBandAn.y,
        times: tEval,
        rtol: 1e-5,
        atol: 1e-7,
        reason: 'CVODE SPGMR vs Band Analytical brusselator_1d',
      );
      expectCloseTrajectory(
        arkImplicitBand.y,
        cvBandAn.y,
        times: tEval,
        rtol: 1e-5,
        atol: 1e-7,
        reason: 'ARKODE Implicit Band vs CVODE Band Analytical brusselator_1d',
      );
      expectCloseTrajectory(
        arkImexBand.y,
        cvBandAn.y,
        times: tEval,
        rtol: 1e-5,
        atol: 1e-7,
        reason: 'ARKODE IMEX Band vs CVODE Band Analytical brusselator_1d',
      );

      final client = oracle;
      if (client != null) {
        final ref = await client.solveIvp(
          system: 'brusselator_1d',
          y0: y0,
          tEval: tEval,
          params: {
            'A': aParam,
            'B': bParam,
            'Du': du,
            'Dv': dv,
            'L': length,
            'n': nGrid,
            'layout': 'interleaved',
            'bc': 'dirichlet',
          },
          method: 'Radau',
          rtol: 1e-10,
          atol: 1e-12,
        );
        expectCloseTrajectory(
          cvBandAn.y,
          ref.y,
          times: tEval,
          rtol: 1e-5,
          atol: 1e-7,
          reason: 'CVODE Band Analytical vs SciPy Radau brusselator_1d',
        );
        expectCloseTrajectory(
          arkImexBand.y,
          ref.y,
          times: tEval,
          rtol: 1e-5,
          atol: 1e-7,
          reason: 'ARKODE IMEX Band vs SciPy Radau brusselator_1d',
        );
      }
    });
  });
}
