// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sundials_solvers/sundials_solvers.dart';
import 'package:test/test.dart';

final class _TestCallbackException implements Exception {
  const _TestCallbackException(this.tag);

  final String tag;

  @override
  String toString() => '_TestCallbackException($tag)';
}

void _robertsonResidual(
  double t,
  Float64List y,
  Float64List yp,
  Float64List r,
) {
  final y0 = y[0];
  final y1 = y[1];
  final y2 = y[2];
  r[0] = yp[0] + 0.04 * y0 - 1.0e4 * y1 * y2;
  r[1] = yp[1] - 0.04 * y0 + 1.0e4 * y1 * y2 + 3.0e7 * y1 * y1;
  r[2] = y0 + y1 + y2 - 1.0;
}

void _robertsonDaeDenseJac(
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

void _heat1dRhs(
  double alpha,
  double h,
  int n,
  Float64List y,
  Float64List ydot,
) {
  final invH2 = alpha / (h * h);
  for (var i = 0; i < n; i++) {
    final left = i > 0 ? y[i - 1] : 0.0;
    final right = i + 1 < n ? y[i + 1] : 0.0;
    ydot[i] = invH2 * (left - 2.0 * y[i] + right);
  }
}

void _heat1dBandJac(double alpha, double h, int n, BandJacobianView jac) {
  final invH2 = alpha / (h * h);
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

void _bratu1dSys(double lambda, int n, Float64List u, Float64List f) {
  final h = 1.0 / (n + 1);
  final invH2 = 1.0 / (h * h);
  for (var i = 0; i < n; i++) {
    final left = i > 0 ? u[i - 1] : 0.0;
    final right = i + 1 < n ? u[i + 1] : 0.0;
    f[i] = invH2 * (left - 2.0 * u[i] + right) + lambda * math.exp(u[i]);
  }
}

void _bratu1dBandJac(
  double lambda,
  int n,
  Float64List u,
  BandJacobianView jac,
) {
  final h = 1.0 / (n + 1);
  final invH2 = 1.0 / (h * h);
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

void main() {
  group('Library metadata', () {
    test('sundialsVersion reports 7.9.0 and matches semver prefix', () {
      final version = sundialsVersion();
      expect(version, equals('7.9.0'));
      expect(version, matches(RegExp(r'^\d+\.\d+\.\d+')));
    });
  });

  group('SundialsContext', () {
    test('lifecycle, error capture, clearLastError, and disposal', () {
      final ctx = SundialsContext();
      expect(ctx.isDisposed, isFalse);
      expect(ctx.lastErrorMessage, isNull);
      expect(ctx.pointer.address, isNonZero);

      // Trigger a native SUNDIALS error on this context via an out-of-range
      // BDF maximum order (> 5).
      expect(
        () => CvodeSolver(
          t0: 0.0,
          y0: [1.0],
          rhs: (t, y, ydot) => ydot[0] = -y[0],
          maxOrder: 100,
          context: ctx,
        ),
        throwsA(isA<SundialsException>()),
      );

      expect(ctx.lastErrorMessage, isNotNull);
      expect(ctx.lastErrorMessage, isNotEmpty);

      ctx.clearLastError();
      expect(ctx.lastErrorMessage, isNull);

      ctx.dispose();
      expect(ctx.isDisposed, isTrue);
      // Idempotent double-dispose.
      ctx.dispose();
      expect(ctx.isDisposed, isTrue);

      expect(() => ctx.pointer, throwsStateError);
      expect(() => ctx.lastErrorMessage, throwsStateError);
      expect(ctx.clearLastError, throwsStateError);
    });
  });

  group('SundialsVector', () {
    late SundialsContext ctx;

    setUp(() {
      ctx = SundialsContext();
    });

    tearDown(() {
      ctx.dispose();
    });

    test(
      'constructors, zero-copy asTypedList, toList copy, copyFrom, fill',
      () {
        final v1 = SundialsVector(4, context: ctx);
        expect(v1.length, equals(4));
        expect(v1.isDisposed, isFalse);
        expect(v1.toList(), equals([0.0, 0.0, 0.0, 0.0]));

        final vZeros = SundialsVector.zeros(3, context: ctx);
        expect(vZeros.toList(), equals([0.0, 0.0, 0.0]));
        vZeros.dispose();

        final src = <double>[1.5, -2.5, 3.25, 4.75];
        final v2 = SundialsVector.fromList(src, context: ctx);
        src[0] = 999.0;
        expect(v2[0], equals(1.5));
        expect(v2[1], equals(-2.5));
        expect(v2[2], equals(3.25));
        expect(v2[3], equals(4.75));

        // Zero-copy live view mutation in both directions.
        final view = v2.asTypedList();
        view[2] = 42.0;
        expect(v2[2], equals(42.0));
        v2[3] = -11.5;
        expect(view[3], equals(-11.5));

        // Independent copy via toList.
        final snapshot = v2.toList();
        snapshot[0] = -123.0;
        expect(v2[0], equals(1.5));

        // copyFrom and fill.
        v1.copyFrom([10.0, 20.0, 30.0, 40.0]);
        expect(v1.toList(), equals([10.0, 20.0, 30.0, 40.0]));

        v1.fill(7.5);
        expect(v1.toList(), equals([7.5, 7.5, 7.5, 7.5]));

        v1.dispose();
        v2.dispose();
      },
    );

    test('argument validation, range checks, and post-dispose StateError', () {
      expect(() => SundialsVector(0, context: ctx), throwsArgumentError);
      expect(() => SundialsVector(-3, context: ctx), throwsArgumentError);
      expect(() => SundialsVector.zeros(0, context: ctx), throwsArgumentError);
      expect(
        () => SundialsVector.fromList(const [], context: ctx),
        throwsArgumentError,
      );

      final v = SundialsVector.fromList([1.0, 2.0, 3.0], context: ctx);
      expect(() => v.copyFrom([1.0, 2.0]), throwsArgumentError);
      expect(() => v[-1], throwsRangeError);
      expect(() => v[3], throwsRangeError);
      expect(() => v[-1] = 0.0, throwsRangeError);
      expect(() => v[3] = 0.0, throwsRangeError);

      v.dispose();
      expect(v.isDisposed, isTrue);
      // Idempotent double-dispose.
      v.dispose();

      expect(() => v.pointer, throwsStateError);
      expect(v.asTypedList, throwsStateError);
      expect(v.toList, throwsStateError);
      expect(() => v.copyFrom([1.0, 2.0, 3.0]), throwsStateError);
      expect(() => v.fill(0.0), throwsStateError);
      expect(() => v[0], throwsStateError);
      expect(() => v[0] = 1.0, throwsStateError);
    });
  });

  group('SundialsDenseMatrix and SundialsBandMatrix', () {
    late SundialsContext ctx;

    setUp(() {
      ctx = SundialsContext();
    });

    tearDown(() {
      ctx.dispose();
    });

    test('SundialsDenseMatrix column-major get/set, zero, bounds, dispose', () {
      final mat = SundialsDenseMatrix(3, 2, context: ctx);
      expect(mat.rows, equals(3));
      expect(mat.cols, equals(2));
      expect(mat.isDisposed, isFalse);

      // Zero-initialized.
      for (var r = 0; r < 3; r++) {
        for (var c = 0; c < 2; c++) {
          expect(mat.get(r, c), equals(0.0));
        }
      }

      // Column-major layout verification: entry(r, c) == data[c * rows + r].
      mat.set(0, 0, 1.0);
      mat.set(1, 0, 2.0);
      mat.set(2, 0, 3.0);
      mat.set(0, 1, 4.0);
      mat.set(1, 1, 5.0);
      mat.set(2, 1, 6.0);

      expect(mat.get(2, 0), equals(3.0));
      expect(mat.get(1, 1), equals(5.0));
      expect(mat.asTypedList(), equals([1.0, 2.0, 3.0, 4.0, 5.0, 6.0]));

      mat.zero();
      expect(mat.asTypedList(), equals([0.0, 0.0, 0.0, 0.0, 0.0, 0.0]));

      // Invalid constructor dimensions and out-of-bounds access.
      expect(
        () => SundialsDenseMatrix(0, 2, context: ctx),
        throwsArgumentError,
      );
      expect(
        () => SundialsDenseMatrix(2, -1, context: ctx),
        throwsArgumentError,
      );
      expect(() => mat.get(-1, 0), throwsRangeError);
      expect(() => mat.get(3, 0), throwsRangeError);
      expect(() => mat.get(0, 2), throwsRangeError);
      expect(() => mat.set(0, -1, 1.0), throwsRangeError);

      mat.dispose();
      expect(mat.isDisposed, isTrue);
      // Idempotent double-dispose.
      mat.dispose();

      expect(() => mat.pointer, throwsStateError);
      expect(() => mat.get(0, 0), throwsStateError);
      expect(() => mat.set(0, 0, 1.0), throwsStateError);
      expect(mat.asTypedList, throwsStateError);
      expect(mat.zero, throwsStateError);
    });

    test('SundialsBandMatrix banded get/set, out-of-band rules, dispose', () {
      final mat = SundialsBandMatrix(
        5,
        upperBandwidth: 1,
        lowerBandwidth: 2,
        context: ctx,
      );
      expect(mat.size, equals(5));
      expect(mat.rows, equals(5));
      expect(mat.cols, equals(5));
      expect(mat.upperBandwidth, equals(1));
      expect(mat.lowerBandwidth, equals(2));
      expect(mat.isDisposed, isFalse);

      // In-band writes and reads.
      mat.set(0, 0, 10.0);
      mat.set(0, 1, 11.0); // superdiagonal (col - row == 1 <= mu)
      mat.set(2, 0, 20.0); // 2nd subdiagonal (row - col == 2 <= ml)
      mat.set(3, 2, 32.0);
      mat.set(4, 4, 44.0);

      expect(mat.get(0, 0), equals(10.0));
      expect(mat.get(0, 1), equals(11.0));
      expect(mat.get(2, 0), equals(20.0));
      expect(mat.get(3, 2), equals(32.0));
      expect(mat.get(4, 4), equals(44.0));

      // Out-of-band (but in-bounds) get returns 0.0; set throws ArgumentError.
      expect(mat.get(0, 2), equals(0.0));
      expect(mat.get(3, 0), equals(0.0));
      expect(mat.get(4, 0), equals(0.0));
      expect(() => mat.set(0, 2, 1.0), throwsArgumentError);
      expect(() => mat.set(3, 0, 1.0), throwsArgumentError);

      // Out-of-bounds throws RangeError.
      expect(() => mat.get(-1, 0), throwsRangeError);
      expect(() => mat.get(5, 0), throwsRangeError);
      expect(() => mat.set(0, 5, 1.0), throwsRangeError);

      // Zero clears in-band entries.
      mat.zero();
      expect(mat.get(0, 0), equals(0.0));
      expect(mat.get(2, 0), equals(0.0));
      expect(mat.get(4, 4), equals(0.0));

      // Invalid constructor arguments.
      expect(
        () => SundialsBandMatrix(
          0,
          upperBandwidth: 0,
          lowerBandwidth: 0,
          context: ctx,
        ),
        throwsArgumentError,
      );
      expect(
        () => SundialsBandMatrix(
          4,
          upperBandwidth: -1,
          lowerBandwidth: 0,
          context: ctx,
        ),
        throwsArgumentError,
      );
      expect(
        () => SundialsBandMatrix(
          4,
          upperBandwidth: 4,
          lowerBandwidth: 0,
          context: ctx,
        ),
        throwsArgumentError,
      );
      expect(
        () => SundialsBandMatrix(
          4,
          upperBandwidth: 0,
          lowerBandwidth: 4,
          context: ctx,
        ),
        throwsArgumentError,
      );

      mat.dispose();
      expect(mat.isDisposed, isTrue);
      mat.dispose();

      expect(() => mat.pointer, throwsStateError);
      expect(() => mat.get(0, 0), throwsStateError);
      expect(() => mat.set(0, 0, 1.0), throwsStateError);
      expect(mat.zero, throwsStateError);
    });
  });

  group('CvodeSolver and solveOde', () {
    test('BDF and Adams solve exponential decay accurately', () {
      const k = 0.7;
      const y0Val = 2.5;
      final tEval = [0.0, 0.5, 1.0, 2.0, 4.0];

      for (final method in CvodeMethod.values) {
        final sol = solveOde(
          t0: 0.0,
          y0: [y0Val],
          tEval: tEval,
          method: method,
          rtol: 1e-10,
          atol: 1e-12,
          rhs: (t, y, ydot) => ydot[0] = -k * y[0],
        );

        expect(sol.t, equals(tEval));
        expect(sol.events, isEmpty);
        expect(sol.stats.numSteps, greaterThan(0));
        expect(sol.stats.numRhsEvals, greaterThan(0));
        expect(sol.stats.lastOrder, greaterThanOrEqualTo(1));
        expect(sol.stats.lastStep, greaterThan(0.0));

        for (var i = 0; i < tEval.length; i++) {
          final expected = y0Val * math.exp(-k * tEval[i]);
          expect(sol.y[i][0], closeTo(expected, 1e-8));
        }
      }
    });

    test('BDF and Adams conserve energy on harmonic oscillator', () {
      final tEval = [
        math.pi / 2,
        math.pi,
        3 * math.pi / 2,
        2 * math.pi,
        4 * math.pi,
      ];

      for (final method in CvodeMethod.values) {
        final sol = solveOde(
          t0: 0.0,
          y0: [1.0, 0.0],
          tEval: tEval,
          method: method,
          rtol: 1e-10,
          atol: 1e-12,
          maxSteps: 5000,
          rhs: (t, y, ydot) {
            ydot[0] = y[1];
            ydot[1] = -y[0];
          },
        );

        for (var i = 0; i < tEval.length; i++) {
          final t = tEval[i];
          final y0 = sol.y[i][0];
          final y1 = sol.y[i][1];
          expect(y0, closeTo(math.cos(t), 1e-7));
          expect(y1, closeTo(-math.sin(t), 1e-7));
          final energy = 0.5 * (y0 * y0 + y1 * y1);
          expect(energy, closeTo(0.5, 1e-7));
        }
      }
    });

    test('vector atolVector and non-negativity constraints', () {
      final tEval = [0.2, 0.5, 1.0, 2.0, 5.0];
      final sol = solveOde(
        t0: 0.0,
        y0: [1.0, 0.0],
        tEval: tEval,
        rtol: 1e-8,
        atolVector: [1e-12, 1e-10],
        constraints: Float64List.fromList([1.0, 1.0]), // both >= 0
        rhs: (t, y, ydot) {
          ydot[0] = -4.0 * y[0];
          ydot[1] = 4.0 * y[0] - 0.5 * y[1];
        },
      );

      for (var i = 0; i < tEval.length; i++) {
        final t = tEval[i];
        final exact0 = math.exp(-4.0 * t);
        final exact1 = (4.0 / 3.5) * (math.exp(-0.5 * t) - math.exp(-4.0 * t));
        expect(sol.y[i][0], greaterThanOrEqualTo(0.0));
        expect(sol.y[i][1], greaterThanOrEqualTo(0.0));
        expect(sol.y[i][0], closeTo(exact0, 1e-6));
        expect(sol.y[i][1], closeTo(exact1, 1e-6));
      }
    });

    test(
      'rootfinding locates harmonic oscillator zero crossings with stopOnRoot false and true',
      () {
        // y0 = cos(t), y1 = -sin(t). Root g(t, y) = y0 crosses zero at
        // pi/2 (decreasing, -1), 3*pi/2 (increasing, +1), 5*pi/2 (-1).
        final solAll = solveOde(
          t0: 0.0,
          y0: [1.0, 0.0],
          tEval: [3.0 * math.pi],
          method: CvodeMethod.adams,
          rtol: 1e-10,
          atol: 1e-12,
          rootCount: 1,
          rootFn: (t, y, gout) => gout[0] = y[0],
          stopOnRoot: false,
          maxSteps: 5000,
          rhs: (t, y, ydot) {
            ydot[0] = y[1];
            ydot[1] = -y[0];
          },
        );

        expect(solAll.t.last, closeTo(3.0 * math.pi, 1e-12));
        expect(solAll.events, hasLength(3));
        expect(solAll.stats.numRootEvals, greaterThan(0));

        expect(solAll.events[0].t, closeTo(math.pi / 2, 1e-8));
        expect(solAll.events[0].rootsFound, equals([-1]));
        expect(solAll.events[0].y[0], closeTo(0.0, 1e-8));

        expect(solAll.events[1].t, closeTo(3 * math.pi / 2, 1e-8));
        expect(solAll.events[1].rootsFound, equals([1]));
        expect(solAll.events[1].y[0], closeTo(0.0, 1e-8));

        expect(solAll.events[2].t, closeTo(5 * math.pi / 2, 1e-8));
        expect(solAll.events[2].rootsFound, equals([-1]));
        expect(solAll.events[2].y[0], closeTo(0.0, 1e-8));

        // Now with stopOnRoot: true, stops at first crossing pi/2.
        final solStop = solveOde(
          t0: 0.0,
          y0: [1.0, 0.0],
          tEval: [3.0 * math.pi],
          method: CvodeMethod.adams,
          rtol: 1e-10,
          atol: 1e-12,
          rootCount: 1,
          rootFn: (t, y, gout) => gout[0] = y[0],
          stopOnRoot: true,
          maxSteps: 5000,
          rhs: (t, y, ydot) {
            ydot[0] = y[1];
            ydot[1] = -y[0];
          },
        );

        expect(solStop.events, hasLength(1));
        expect(solStop.events.first.t, closeTo(math.pi / 2, 1e-8));
        expect(solStop.events.first.rootsFound, equals([-1]));
        expect(solStop.t.last, closeTo(math.pi / 2, 1e-8));
      },
    );

    test('analytical dense Jacobian matches finite-difference Jacobian', () {
      const mu = 50.0;
      final tEval = [10.0, 40.0, 80.0];
      var jacCalls = 0;

      void vdpRhs(double t, Float64List y, Float64List ydot) {
        final y0 = y[0];
        final y1 = y[1];
        ydot[0] = y1;
        ydot[1] = mu * (1.0 - y0 * y0) * y1 - y0;
      }

      final solFd = solveOde(
        t0: 0.0,
        y0: [2.0, 0.0],
        tEval: tEval,
        rtol: 1e-9,
        atol: 1e-11,
        maxSteps: 10000,
        rhs: vdpRhs,
      );

      final solAn = solveOde(
        t0: 0.0,
        y0: [2.0, 0.0],
        tEval: tEval,
        rtol: 1e-9,
        atol: 1e-11,
        maxSteps: 10000,
        rhs: vdpRhs,
        denseJac: (t, y, fy, jac) {
          jacCalls++;
          final y0 = y[0];
          final y1 = y[1];
          jac.set(0, 0, 0.0);
          jac.set(0, 1, 1.0);
          jac.set(1, 0, -2.0 * mu * y0 * y1 - 1.0);
          jac.set(1, 1, mu * (1.0 - y0 * y0));
        },
      );

      expect(jacCalls, greaterThan(0));
      for (var i = 0; i < tEval.length; i++) {
        expect(solAn.y[i][0], closeTo(solFd.y[i][0], 1e-6));
        expect(solAn.y[i][1], closeTo(solFd.y[i][1], 1e-6));
      }
    });

    test(
      'analytical banded Jacobian on 1D heat equation matches FD Jacobian',
      () {
        const n = 15;
        const alpha = 0.1;
        const h = 1.0 / (n + 1);
        final y0 = List<double>.generate(
          n,
          (i) => math.sin(math.pi * (i + 1) * h),
        );
        final tEval = [0.1, 0.5, 1.0];
        var bandJacCalls = 0;

        final solFd = solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-9,
          atol: 1e-11,
          linearSolver: const BandLinearSolver(
            upperBandwidth: 1,
            lowerBandwidth: 1,
          ),
          rhs: (t, y, ydot) => _heat1dRhs(alpha, h, n, y, ydot),
        );

        final solAn = solveOde(
          t0: 0.0,
          y0: y0,
          tEval: tEval,
          rtol: 1e-9,
          atol: 1e-11,
          linearSolver: const BandLinearSolver(
            upperBandwidth: 1,
            lowerBandwidth: 1,
          ),
          rhs: (t, y, ydot) => _heat1dRhs(alpha, h, n, y, ydot),
          bandJac: (t, y, fy, jac) {
            bandJacCalls++;
            _heat1dBandJac(alpha, h, n, jac);
          },
        );

        expect(bandJacCalls, greaterThan(0));
        for (var k = 0; k < tEval.length; k++) {
          for (var i = 0; i < n; i++) {
            expect(solAn.y[k][i], closeTo(solFd.y[k][i], 1e-7));
          }
        }
      },
    );

    test('all 4 Krylov linear solvers produce accurate results', () {
      final tEval = [0.5, 1.5, 3.0];
      void linearRhs(double t, Float64List y, Float64List ydot) {
        ydot[0] = -1.0 * y[0] + 0.5 * y[1];
        ydot[1] = -0.5 * y[0] - 2.0 * y[1] + 0.2 * y[2];
        ydot[2] = 0.2 * y[1] - 3.0 * y[2] + 0.1 * y[3];
        ydot[3] = 0.1 * y[2] - 0.5 * y[3];
      }

      final ref = solveOde(
        t0: 0.0,
        y0: [1.0, 0.5, -0.5, 2.0],
        tEval: tEval,
        rtol: 1e-10,
        atol: 1e-12,
        rhs: linearRhs,
      );

      final krylovSolvers = <LinearSolverConfig>[
        const SpgmrLinearSolver(
          maxKrylovDim: 10,
          gsType: GramSchmidtType.modified,
        ),
        const SpfgmrLinearSolver(
          maxKrylovDim: 10,
          gsType: GramSchmidtType.classical,
        ),
        const SpbcgsLinearSolver(maxKrylovDim: 10),
        const SptfqmrLinearSolver(maxKrylovDim: 10),
      ];

      for (final ls in krylovSolvers) {
        final sol = solveOde(
          t0: 0.0,
          y0: [1.0, 0.5, -0.5, 2.0],
          tEval: tEval,
          rtol: 1e-9,
          atol: 1e-11,
          linearSolver: ls,
          rhs: linearRhs,
        );

        for (var k = 0; k < tEval.length; k++) {
          for (var i = 0; i < 4; i++) {
            expect(sol.y[k][i], closeTo(ref.y[k][i], 1e-6));
          }
        }
      }
    });

    test('backward integration recovers initial state', () {
      final sol = solveOde(
        t0: 1.0,
        y0: [math.exp(-1.0)],
        tEval: [0.5, 0.0],
        rtol: 1e-10,
        atol: 1e-12,
        rhs: (t, y, ydot) => ydot[0] = -y[0],
      );

      expect(sol.t, equals([0.5, 0.0]));
      expect(sol.y[0][0], closeTo(math.exp(-0.5), 1e-8));
      expect(sol.y[1][0], closeTo(1.0, 1e-8));
    });

    test('reInit resets solver state cleanly for a second solve', () {
      final solver = CvodeSolver(
        t0: 0.0,
        y0: [1.0],
        rtol: 1e-10,
        atol: 1e-12,
        rhs: (t, y, ydot) => ydot[0] = -y[0],
      );
      try {
        final sol1 = solver.integrate([1.0]);
        expect(sol1.y.last[0], closeTo(math.exp(-1.0), 1e-8));

        solver.reInit(0.0, [3.5]);
        expect(solver.currentT, equals(0.0));
        final sol2 = solver.integrate([1.0]);
        expect(sol2.y.last[0], closeTo(3.5 * math.exp(-1.0), 1e-8));
      } finally {
        solver.dispose();
      }
    });

    test('callback exception propagation across rhs, rootFn, and denseJac', () {
      // 1. Exception in rhs.
      final rhsSolver = CvodeSolver(
        t0: 0.0,
        y0: [1.0],
        rhs: (t, y, ydot) {
          throw const _TestCallbackException('cvode-rhs');
        },
      );
      try {
        expect(
          () => rhsSolver.step(1.0),
          throwsA(
            isA<_TestCallbackException>().having(
              (e) => e.tag,
              'tag',
              'cvode-rhs',
            ),
          ),
        );
      } finally {
        rhsSolver.dispose();
        expect(rhsSolver.isDisposed, isTrue);
      }

      // 2. Exception in rootFn.
      final rootSolver = CvodeSolver(
        t0: 0.0,
        y0: [1.0],
        rhs: (t, y, ydot) => ydot[0] = -y[0],
        rootCount: 1,
        rootFn: (t, y, gout) {
          throw const _TestCallbackException('cvode-root');
        },
      );
      try {
        expect(
          () => rootSolver.step(1.0),
          throwsA(
            isA<_TestCallbackException>().having(
              (e) => e.tag,
              'tag',
              'cvode-root',
            ),
          ),
        );
      } finally {
        rootSolver.dispose();
        expect(rootSolver.isDisposed, isTrue);
      }

      // 3. Exception in denseJac.
      final jacSolver = CvodeSolver(
        t0: 0.0,
        y0: [1.0],
        rhs: (t, y, ydot) => ydot[0] = -10.0 * y[0],
        denseJac: (t, y, fy, jac) {
          throw const _TestCallbackException('cvode-jac');
        },
      );
      try {
        expect(
          () => jacSolver.step(1.0),
          throwsA(
            isA<_TestCallbackException>().having(
              (e) => e.tag,
              'tag',
              'cvode-jac',
            ),
          ),
        );
      } finally {
        jacSolver.dispose();
        expect(jacSolver.isDisposed, isTrue);
      }
    });

    test('double dispose and use-after-dispose throw StateError', () {
      final solver = CvodeSolver(
        t0: 0.0,
        y0: [1.0],
        rhs: (t, y, ydot) => ydot[0] = -y[0],
      );
      solver.dispose();
      expect(solver.isDisposed, isTrue);
      solver.dispose();

      expect(() => solver.step(1.0), throwsStateError);
      expect(() => solver.integrate([1.0]), throwsStateError);
      expect(() => solver.reInit(0.0, [1.0]), throwsStateError);
      expect(solver.getStats, throwsStateError);
    });
  });

  group('ArkodeSolver and solveArkode', () {
    test('ArkodeMode.explicit integrates harmonic oscillator accurately', () {
      final tEval = [0.5, math.pi / 2, math.pi, 2 * math.pi];
      final sol = solveArkode(
        t0: 0.0,
        y0: [1.0, 0.0],
        tEval: tEval,
        mode: ArkodeMode.explicit,
        rtol: 1e-9,
        atol: 1e-11,
        fExplicit: (t, y, ydot) {
          ydot[0] = y[1];
          ydot[1] = -y[0];
        },
      );

      expect(sol.stats.numSteps, greaterThan(0));
      expect(sol.stats.numFeEvals, greaterThan(0));
      expect(sol.stats.numFiEvals, equals(0));
      expect(sol.stats.numLinSolvSetups, equals(0));

      for (var i = 0; i < tEval.length; i++) {
        expect(sol.y[i][0], closeTo(math.cos(tEval[i]), 1e-7));
        expect(sol.y[i][1], closeTo(-math.sin(tEval[i]), 1e-7));
      }
    });

    test('ArkodeMode.implicit DIRK with FD and analytical dense Jacobian', () {
      final tEval = [0.1, 0.5, 1.0];
      var jacCalls = 0;

      void stiffRhs(double t, Float64List y, Float64List ydot) {
        ydot[0] = -100.0 * y[0] + y[1];
        ydot[1] = -y[1];
      }

      final solFd = solveArkode(
        t0: 0.0,
        y0: [1.0, 1.0],
        tEval: tEval,
        mode: ArkodeMode.implicit,
        rtol: 1e-9,
        atol: 1e-11,
        maxSteps: 5000,
        fImplicit: stiffRhs,
      );

      final solAn = solveArkode(
        t0: 0.0,
        y0: [1.0, 1.0],
        tEval: tEval,
        mode: ArkodeMode.implicit,
        rtol: 1e-9,
        atol: 1e-11,
        maxSteps: 5000,
        fImplicit: stiffRhs,
        denseJac: (t, y, fy, jac) {
          jacCalls++;
          jac.set(0, 0, -100.0);
          jac.set(0, 1, 1.0);
          jac.set(1, 0, 0.0);
          jac.set(1, 1, -1.0);
        },
      );

      expect(jacCalls, greaterThan(0));
      expect(solAn.stats.numFiEvals, greaterThan(0));
      expect(solAn.stats.numLinSolvSetups, greaterThan(0));

      for (var i = 0; i < tEval.length; i++) {
        final t = tEval[i];
        final exact1 = math.exp(-t);
        final exact0 = (98.0 / 99.0) * math.exp(-100.0 * t) + exact1 / 99.0;
        expect(solFd.y[i][0], closeTo(exact0, 1e-6));
        expect(solFd.y[i][1], closeTo(exact1, 1e-6));
        expect(solAn.y[i][0], closeTo(exact0, 1e-6));
        expect(solAn.y[i][1], closeTo(exact1, 1e-6));
      }
    });

    test('ArkodeMode.imex splits stiff linear and nonstiff forcing terms', () {
      // y' = -50 * y + cos(t), y(0) = 1.0
      const a = 50.0;
      final tEval = [0.2, 1.0, 2.5, 4.0];

      final sol = solveArkode(
        t0: 0.0,
        y0: [1.0],
        tEval: tEval,
        mode: ArkodeMode.imex,
        order: 4,
        rtol: 1e-9,
        atol: 1e-11,
        maxSteps: 5000,
        fExplicit: (t, y, ydot) => ydot[0] = math.cos(t),
        fImplicit: (t, y, ydot) => ydot[0] = -a * y[0],
        denseJac: (t, y, fy, jac) => jac.set(0, 0, -a),
      );

      expect(sol.stats.numFeEvals, greaterThan(0));
      expect(sol.stats.numFiEvals, greaterThan(0));

      for (var i = 0; i < tEval.length; i++) {
        final t = tEval[i];
        final denom = a * a + 1.0;
        final exact =
            (1.0 - a / denom) * math.exp(-a * t) +
            (a * math.cos(t) + math.sin(t)) / denom;
        expect(sol.y[i][0], closeTo(exact, 1e-6));
      }
    });

    test('rootfinding, order option, and reInit', () {
      final solver = ArkodeSolver(
        t0: 0.0,
        y0: [1.0, 0.0],
        mode: ArkodeMode.explicit,
        order: 4,
        rtol: 1e-9,
        atol: 1e-11,
        rootCount: 1,
        rootFn: (t, y, gout) => gout[0] = y[0],
        fExplicit: (t, y, ydot) {
          ydot[0] = y[1];
          ydot[1] = -y[0];
        },
      );
      try {
        final sol1 = solver.integrate([2.0 * math.pi], stopOnRoot: false);
        expect(sol1.events, hasLength(2));
        expect(sol1.events[0].t, closeTo(math.pi / 2, 1e-7));
        expect(sol1.events[0].rootsFound, equals([-1]));
        expect(sol1.events[1].t, closeTo(3 * math.pi / 2, 1e-7));
        expect(sol1.events[1].rootsFound, equals([1]));

        solver.reInit(0.0, [2.0, 0.0]);
        final sol2 = solver.integrate([math.pi], stopOnRoot: true);
        expect(sol2.events, hasLength(1));
        expect(sol2.events.first.t, closeTo(math.pi / 2, 1e-7));
        expect(sol2.t.last, closeTo(math.pi / 2, 1e-7));
      } finally {
        solver.dispose();
      }
    });

    test('callback exception propagation and post-dispose StateError', () {
      final expSolver = ArkodeSolver(
        t0: 0.0,
        y0: [1.0],
        mode: ArkodeMode.explicit,
        fExplicit: (t, y, ydot) {
          throw const _TestCallbackException('arkode-fe');
        },
      );
      try {
        expect(
          () => expSolver.step(1.0),
          throwsA(
            isA<_TestCallbackException>().having(
              (e) => e.tag,
              'tag',
              'arkode-fe',
            ),
          ),
        );
      } finally {
        expSolver.dispose();
      }

      final jacSolver = ArkodeSolver(
        t0: 0.0,
        y0: [1.0],
        mode: ArkodeMode.implicit,
        fImplicit: (t, y, ydot) => ydot[0] = -10.0 * y[0],
        denseJac: (t, y, fy, jac) {
          throw const _TestCallbackException('arkode-jac');
        },
      );
      try {
        expect(
          () => jacSolver.step(1.0),
          throwsA(
            isA<_TestCallbackException>().having(
              (e) => e.tag,
              'tag',
              'arkode-jac',
            ),
          ),
        );
      } finally {
        jacSolver.dispose();
      }

      // Double-dispose and post-dispose StateError.
      expSolver.dispose();
      expect(expSolver.isDisposed, isTrue);
      expect(() => expSolver.step(1.0), throwsStateError);
      expect(() => expSolver.integrate([1.0]), throwsStateError);
      expect(() => expSolver.reInit(0.0, [1.0]), throwsStateError);
      expect(expSolver.getStats, throwsStateError);
    });
  });

  group('IdaSolver and solveDae', () {
    test(
      'Robertson index-1 DAE with calcIc, variableIds, and mass conservation',
      () {
        // Intentionally provide inconsistent algebraic value y2 = 0.5 and
        // inconsistent initial derivatives yp0 = [0, 0, 0].
        final solver = IdaSolver(
          t0: 0.0,
          y0: [1.0, 0.0, 0.5],
          yp0: [0.0, 0.0, 0.0],
          residual: _robertsonResidual,
          rtol: 1e-8,
          atolVector: [1e-10, 1e-14, 1e-10],
          variableIds: Float64List.fromList([1.0, 1.0, 0.0]),
          suppressAlgebraicError: true,
          maxSteps: 5000,
        );
        try {
          final ic = solver.calcIc(tOut1: 1e-4);
          expect(ic.y[0] + ic.y[1] + ic.y[2], closeTo(1.0, 1e-12));
          expect(ic.y[2], closeTo(0.0, 1e-12));
          expect(ic.yp[0], closeTo(-0.04, 1e-10));
          expect(ic.yp[1], closeTo(0.04, 1e-10));

          final sol = solver.integrate([0.4, 4.0, 40.0, 400.0]);
          expect(sol.stats.numSteps, greaterThan(0));
          expect(sol.stats.numResEvals, greaterThan(0));

          for (var i = 0; i < sol.t.length; i++) {
            final mass = sol.y[i][0] + sol.y[i][1] + sol.y[i][2];
            expect((mass - 1.0).abs(), lessThan(1e-12));
          }
        } finally {
          solver.dispose();
        }
      },
    );

    test(
      'solveDae analytical dense Jacobian matches FD Jacobian on Robertson',
      () {
        var jacCalls = 0;
        final tEval = [0.4, 4.0, 40.0];

        final solFd = solveDae(
          t0: 0.0,
          y0: [1.0, 0.0, 0.0],
          yp0: [0.0, 0.0, 0.0],
          tEval: tEval,
          residual: _robertsonResidual,
          rtol: 1e-8,
          atolVector: [1e-10, 1e-14, 1e-10],
          variableIds: Float64List.fromList([1.0, 1.0, 0.0]),
          suppressAlgebraicError: true,
          calcIc: true,
          maxSteps: 5000,
        );

        final solAn = solveDae(
          t0: 0.0,
          y0: [1.0, 0.0, 0.0],
          yp0: [0.0, 0.0, 0.0],
          tEval: tEval,
          residual: _robertsonResidual,
          rtol: 1e-8,
          atolVector: [1e-10, 1e-14, 1e-10],
          variableIds: Float64List.fromList([1.0, 1.0, 0.0]),
          suppressAlgebraicError: true,
          calcIc: true,
          maxSteps: 5000,
          denseJac: (t, cj, y, yp, r, jac) {
            jacCalls++;
            _robertsonDaeDenseJac(t, cj, y, yp, r, jac);
          },
        );

        expect(jacCalls, greaterThan(0));
        for (var k = 0; k < tEval.length; k++) {
          final mass = solAn.y[k][0] + solAn.y[k][1] + solAn.y[k][2];
          expect((mass - 1.0).abs(), lessThan(1e-12));
          for (var i = 0; i < 3; i++) {
            expect(solAn.y[k][i], closeTo(solFd.y[k][i], 1e-6));
          }
        }
      },
    );

    test('IDA rootfinding and reInit', () {
      // Index-1 DAE: y0' = -y0, y0 + y1 = 1. Root g = y0 - 0.5 at t = ln(2).
      final solver = IdaSolver(
        t0: 0.0,
        y0: [1.0, 0.0],
        yp0: [-1.0, 1.0],
        residual: (t, y, yp, r) {
          r[0] = yp[0] + y[0];
          r[1] = y[0] + y[1] - 1.0;
        },
        variableIds: Float64List.fromList([1.0, 0.0]),
        suppressAlgebraicError: true,
        rtol: 1e-10,
        atol: 1e-12,
        rootCount: 1,
        rootFn: (t, y, yp, gout) => gout[0] = y[0] - 0.5,
      );
      try {
        final sol1 = solver.integrate([2.0], stopOnRoot: false);
        expect(sol1.events, hasLength(1));
        expect(sol1.events.first.t, closeTo(math.ln2, 1e-8));
        expect(sol1.events.first.rootsFound, equals([-1]));
        expect(sol1.y.last[0], closeTo(math.exp(-2.0), 1e-8));
        expect(sol1.y.last[1], closeTo(1.0 - math.exp(-2.0), 1e-8));

        // Reinitialize with y0 = 2.0 (so y0 crosses 0.5 at t = ln(4)).
        solver.reInit(0.0, [2.0, -1.0], [-2.0, 2.0]);
        final sol2 = solver.integrate([2.0], stopOnRoot: true);
        expect(sol2.events, hasLength(1));
        expect(sol2.events.first.t, closeTo(math.log(4.0), 1e-8));
        expect(sol2.t.last, closeTo(math.log(4.0), 1e-8));
      } finally {
        solver.dispose();
      }
    });

    test('IDA callback exception propagation and post-dispose StateError', () {
      final resSolver = IdaSolver(
        t0: 0.0,
        y0: [1.0],
        yp0: [-1.0],
        residual: (t, y, yp, r) {
          throw const _TestCallbackException('ida-res');
        },
      );
      try {
        expect(
          () => resSolver.step(1.0),
          throwsA(
            isA<_TestCallbackException>().having(
              (e) => e.tag,
              'tag',
              'ida-res',
            ),
          ),
        );
      } finally {
        resSolver.dispose();
      }

      final jacSolver = IdaSolver(
        t0: 0.0,
        y0: [1.0],
        yp0: [-1.0],
        residual: (t, y, yp, r) => r[0] = yp[0] + y[0],
        denseJac: (t, cj, y, yp, r, jac) {
          throw const _TestCallbackException('ida-jac');
        },
      );
      try {
        expect(
          () => jacSolver.step(1.0),
          throwsA(
            isA<_TestCallbackException>().having(
              (e) => e.tag,
              'tag',
              'ida-jac',
            ),
          ),
        );
      } finally {
        jacSolver.dispose();
      }

      resSolver.dispose();
      expect(resSolver.isDisposed, isTrue);
      expect(() => resSolver.calcIc(tOut1: 0.1), throwsStateError);
      expect(() => resSolver.step(1.0), throwsStateError);
      expect(() => resSolver.integrate([1.0]), throwsStateError);
      expect(() => resSolver.reInit(0.0, [1.0], [-1.0]), throwsStateError);
      expect(resSolver.getStats, throwsStateError);
    });
  });

  group('KinsolSolver and solveNonlinear', () {
    test('all 4 strategies converge to identical root on coupled system', () {
      // System: F0 = 3*u0 - cos(u1) - 1 = 0, F1 = 3*u1 - sin(u0) - 1 = 0
      // Equivalent fixed-point map: G(u) = [(cos(u1)+1)/3, (sin(u0)+1)/3].
      void coupledSys(Float64List u, Float64List f) {
        f[0] = 3.0 * u[0] - math.cos(u[1]) - 1.0;
        f[1] = 3.0 * u[1] - math.sin(u[0]) - 1.0;
      }

      final solNewton = solveNonlinear(
        initialGuess: [0.5, 0.5],
        system: coupledSys,
        strategy: KinsolStrategy.newton,
        funcNormTol: 1e-12,
      );

      final solLineSearch = solveNonlinear(
        initialGuess: [0.5, 0.5],
        system: coupledSys,
        strategy: KinsolStrategy.lineSearch,
        funcNormTol: 1e-12,
      );

      final solPicard = solveNonlinear(
        initialGuess: [0.5, 0.5],
        system: coupledSys,
        strategy: KinsolStrategy.picard,
        andersonDepth: 3,
        funcNormTol: 1e-12,
        denseJac: (u, fu, jac) {
          // Linear operator L = 3 * I for Picard splitting L u - N(u) = 0.
          jac.set(0, 0, 3.0);
          jac.set(0, 1, 0.0);
          jac.set(1, 0, 0.0);
          jac.set(1, 1, 3.0);
        },
      );

      final solFixedPoint = solveNonlinear(
        initialGuess: [0.5, 0.5],
        system: (u, g) {
          g[0] = (math.cos(u[1]) + 1.0) / 3.0;
          g[1] = (math.sin(u[0]) + 1.0) / 3.0;
        },
        strategy: KinsolStrategy.fixedPoint,
        andersonDepth: 3,
        damping: 0.8,
        funcNormTol: 1e-12,
      );

      expect(solNewton.residualNorm, lessThan(1e-11));
      expect(solLineSearch.residualNorm, lessThan(1e-11));
      expect(solPicard.residualNorm, lessThan(1e-11));
      expect(solNewton.stats.numNonlinSolvIters, greaterThan(0));
      expect(solNewton.stats.numFuncEvals, greaterThan(0));

      for (final candidate in [solLineSearch, solPicard, solFixedPoint]) {
        expect(candidate.u[0], closeTo(solNewton.u[0], 1e-9));
        expect(candidate.u[1], closeTo(solNewton.u[1], 1e-9));
      }
    });

    test('dense, banded, and SPGMR Krylov linear solvers on 1D Bratu', () {
      const n = 12;
      const lambda = 1.0;
      final u0 = List<double>.filled(n, 0.0);
      var bandJacCalls = 0;

      final solDense = solveNonlinear(
        initialGuess: u0,
        system: (u, f) => _bratu1dSys(lambda, n, u, f),
        linearSolver: const DenseLinearSolver(),
        funcNormTol: 1e-12,
      );

      final solBand = solveNonlinear(
        initialGuess: u0,
        system: (u, f) => _bratu1dSys(lambda, n, u, f),
        linearSolver: const BandLinearSolver(
          upperBandwidth: 1,
          lowerBandwidth: 1,
        ),
        bandJac: (u, fu, jac) {
          bandJacCalls++;
          _bratu1dBandJac(lambda, n, u, jac);
        },
        funcNormTol: 1e-12,
      );

      final solKrylov = solveNonlinear(
        initialGuess: u0,
        system: (u, f) => _bratu1dSys(lambda, n, u, f),
        linearSolver: const SpgmrLinearSolver(maxKrylovDim: 20),
        funcNormTol: 1e-11,
      );

      expect(bandJacCalls, greaterThan(0));
      expect(solDense.residualNorm, lessThan(1e-10));
      expect(solBand.residualNorm, lessThan(1e-10));
      expect(solKrylov.residualNorm, lessThan(1e-10));

      for (var i = 0; i < n; i++) {
        expect(solBand.u[i], closeTo(solDense.u[i], 1e-9));
        expect(solKrylov.u[i], closeTo(solDense.u[i], 1e-8));
      }
    });

    test('analytical dense Jacobian, custom uScale/fScale, and constraints', () {
      var jacCalls = 0;
      // Poorly scaled system: u0^2 - 4e-6 = 0 (u0 > 0), u1^2 - 4e6 = 0 (u1 > 0).
      // Exact positive solution: [2e-3, 2e3].
      final sol = solveNonlinear(
        initialGuess: [1e-2, 1e3],
        system: (u, f) {
          f[0] = u[0] * u[0] - 4.0e-6;
          f[1] = u[1] * u[1] - 4.0e6;
        },
        denseJac: (u, fu, jac) {
          jacCalls++;
          jac.set(0, 0, 2.0 * u[0]);
          jac.set(0, 1, 0.0);
          jac.set(1, 0, 0.0);
          jac.set(1, 1, 2.0 * u[1]);
        },
        uScale: [1.0e3, 1.0e-3],
        fScale: [1.0e6, 1.0e-6],
        constraints: Float64List.fromList([2.0, 2.0]), // strictly positive
        funcNormTol: 1e-12,
      );

      expect(jacCalls, greaterThan(0));
      expect(sol.u[0], closeTo(2.0e-3, 1e-11));
      expect(sol.u[1], closeTo(2.0e3, 1e-6));
    });

    test(
      'KINSOL callback exception propagation and post-dispose StateError',
      () {
        final sysSolver = KinsolSolver(
          size: 2,
          system: (u, f) {
            throw const _TestCallbackException('kinsol-sys');
          },
        );
        try {
          expect(
            () => sysSolver.solve([1.0, 1.0]),
            throwsA(
              isA<_TestCallbackException>().having(
                (e) => e.tag,
                'tag',
                'kinsol-sys',
              ),
            ),
          );
        } finally {
          sysSolver.dispose();
        }

        final jacSolver = KinsolSolver(
          size: 2,
          system: (u, f) {
            f[0] = u[0] * u[0] - 1.0;
            f[1] = u[1] * u[1] - 4.0;
          },
          denseJac: (u, fu, jac) {
            throw const _TestCallbackException('kinsol-jac');
          },
        );
        try {
          expect(
            () => jacSolver.solve([2.0, 3.0]),
            throwsA(
              isA<_TestCallbackException>().having(
                (e) => e.tag,
                'tag',
                'kinsol-jac',
              ),
            ),
          );
        } finally {
          jacSolver.dispose();
        }

        sysSolver.dispose();
        expect(sysSolver.isDisposed, isTrue);
        expect(() => sysSolver.solve([1.0, 1.0]), throwsStateError);
        expect(sysSolver.getStats, throwsStateError);
      },
    );
  });

  group('Multi-isolate concurrency', () {
    test(
      '4 concurrent Isolates solve CVODE, ARKODE, IDA, and KINSOL in parallel',
      () async {
        final cvodeFuture = Isolate.run(() {
          final sol = solveOde(
            t0: 0.0,
            y0: [1.0, 0.0],
            tEval: [math.pi],
            method: CvodeMethod.adams,
            rtol: 1e-10,
            atol: 1e-12,
            rhs: (t, y, ydot) {
              ydot[0] = y[1];
              ydot[1] = -y[0];
            },
          );
          return sol.y.last.toList();
        });

        final arkodeFuture = Isolate.run(() {
          final sol = solveArkode(
            t0: 0.0,
            y0: [2.0],
            tEval: [1.0],
            mode: ArkodeMode.explicit,
            rtol: 1e-10,
            atol: 1e-12,
            fExplicit: (t, y, ydot) => ydot[0] = -0.5 * y[0],
          );
          return sol.y.last.toList();
        });

        final idaFuture = Isolate.run(() {
          final sol = solveDae(
            t0: 0.0,
            y0: [1.0, 0.0, 0.0],
            yp0: [0.0, 0.0, 0.0],
            tEval: [4.0],
            residual: _robertsonResidual,
            variableIds: Float64List.fromList([1.0, 1.0, 0.0]),
            suppressAlgebraicError: true,
            calcIc: true,
            rtol: 1e-8,
            atolVector: [1e-10, 1e-14, 1e-10],
            maxSteps: 5000,
          );
          return sol.y.last.toList();
        });

        final kinsolFuture = Isolate.run(() {
          final sol = solveNonlinear(
            initialGuess: [-1.2, 1.0],
            system: (u, f) {
              f[0] = 1.0 - u[0];
              f[1] = 10.0 * (u[1] - u[0] * u[0]);
            },
            funcNormTol: 1e-12,
          );
          return sol.u.toList();
        });

        final results = await Future.wait<List<double>>([
          cvodeFuture,
          arkodeFuture,
          idaFuture,
          kinsolFuture,
        ]);

        // CVODE harmonic oscillator at t = pi -> [-1, 0].
        expect(results[0][0], closeTo(-1.0, 1e-7));
        expect(results[0][1], closeTo(0.0, 1e-7));

        // ARKODE exponential decay at t = 1 -> 2 * exp(-0.5).
        expect(results[1][0], closeTo(2.0 * math.exp(-0.5), 1e-8));

        // IDA Robertson mass conservation at t = 4.
        final mass = results[2][0] + results[2][1] + results[2][2];
        expect((mass - 1.0).abs(), lessThan(1e-12));

        // KINSOL Rosenbrock root -> [1, 1].
        expect(results[3][0], closeTo(1.0, 1e-10));
        expect(results[3][1], closeTo(1.0, 1e-10));
      },
    );
  });
}
