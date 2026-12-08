// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:math' as math;

import 'package:sundials_solvers/sundials_solvers.dart';
import 'package:test/test.dart';

void main() {
  group('ForwardSensitivity', () {
    const tEval = [0.0, 0.5, 1.0, 2.0, 4.0];

    test('approximates dy/dp of exponential decay by finite differences', () {
      const k = 0.7;
      final sensitivity = ForwardSensitivity(parameters: [k]);
      final p = sensitivity.parameters;
      final solution = solveOde(
        t0: 0,
        y0: [1],
        tEval: tEval,
        rtol: 1e-8,
        atol: 1e-10,
        rhs: (t, y, ydot) => ydot[0] = -p[0] * y[0],
        sensitivity: sensitivity,
      );
      final sens = solution.sensitivities!;
      expect(sens, hasLength(tEval.length));
      for (var i = 0; i < tEval.length; i++) {
        final t = tEval[i];
        expect(solution.y[i][0], closeTo(math.exp(-k * t), 1e-8));
        expect(sens[i], hasLength(1));
        expect(sens[i][0][0], closeTo(-t * math.exp(-k * t), 1e-6));
      }
      expect(p[0], k, reason: 'The parameter is restored after perturbing.');
    });

    test('uses an analytical sensitivity right-hand side', () {
      const k = 0.7;
      var sensRhsCalls = 0;
      final solution = solveOde(
        t0: 0,
        y0: [1],
        tEval: tEval,
        rtol: 1e-10,
        atol: 1e-12,
        rhs: (t, y, ydot) => ydot[0] = -k * y[0],
        sensitivity: ForwardSensitivity(
          parameters: [k],
          rhs: (t, y, ydot, index, s, sdot) {
            sensRhsCalls++;
            expect(index, 0);
            sdot[0] = -k * s[0] - y[0];
          },
        ),
      );
      expect(sensRhsCalls, greaterThan(0));
      for (var i = 0; i < tEval.length; i++) {
        final t = tEval[i];
        expect(
          solution.sensitivities![i][0][0],
          closeTo(-t * math.exp(-k * t), 1e-8),
        );
      }
    });

    test('handles several parameters, initial sensitivities, and the '
        'staggered method', () {
      // y = y0 exp(-k t), so dy/dk = -t y, and dy/dy0 = exp(-k t).
      const k = 1.3;
      const y0 = 2.5;
      final sensitivity = ForwardSensitivity(
        parameters: [k, y0],
        initialSensitivities: [
          [0, 0],
          [1, 0],
        ],
        method: SensitivityMethod.staggered,
      );
      final p = sensitivity.parameters;
      // A second, parameter-free component checks the vector layout.
      final solution = solveOde(
        t0: 0,
        y0: [y0, 1],
        tEval: tEval,
        rtol: 1e-8,
        atol: 1e-10,
        rhs: (t, y, ydot) {
          ydot[0] = -p[0] * y[0];
          ydot[1] = -y[1];
        },
        sensitivity: sensitivity,
      );
      for (var i = 0; i < tEval.length; i++) {
        final t = tEval[i];
        final y = y0 * math.exp(-k * t);
        final [dk, dy0] = solution.sensitivities![i];
        expect(dk[0], closeTo(-t * y, 1e-6));
        expect(dk[1], closeTo(0, 1e-9));
        expect(dy0[0], closeTo(math.exp(-k * t), 1e-6));
        expect(dy0[1], closeTo(0, 1e-9));
      }
    });

    test('restarts with changed parameters after reInit', () {
      final sensitivity = ForwardSensitivity(parameters: [0.7]);
      final p = sensitivity.parameters;
      final solver = CvodeSolver(
        t0: 0,
        y0: [1],
        rtol: 1e-8,
        atol: 1e-10,
        rhs: (t, y, ydot) => ydot[0] = -p[0] * y[0],
        sensitivity: sensitivity,
      );
      addTearDown(solver.dispose);
      expect(solver.sensitivity, same(sensitivity));
      solver.integrate([1, 2]);

      p[0] = 0.3;
      solver.reInit(0, [1]);
      expect(solver.getSensitivities()[0][0], 0);
      final solution = solver.integrate([1, 2]);
      for (var i = 0; i < 2; i++) {
        final t = solution.t[i];
        expect(solution.y[i][0], closeTo(math.exp(-0.3 * t), 1e-8));
        expect(
          solution.sensitivities![i][0][0],
          closeTo(-t * math.exp(-0.3 * t), 1e-6),
        );
      }
      expect(solver.getSensitivities()[0][0], solution.sensitivities![1][0][0]);
    });

    test('records the sensitivities at roots', () {
      final sensitivity = ForwardSensitivity(parameters: [0.7]);
      final p = sensitivity.parameters;
      final solution = solveOde(
        t0: 0,
        y0: [1],
        tEval: [1, 2, 3],
        rhs: (t, y, ydot) => ydot[0] = -p[0] * y[0],
        rootCount: 1,
        rootFn: (t, y, gout) => gout[0] = y[0] - 0.5,
        stopOnRoot: true,
        sensitivity: sensitivity,
      );
      expect(solution.events, hasLength(1));
      expect(solution.sensitivities, hasLength(solution.t.length));
      final tRoot = solution.t.last;
      expect(tRoot, closeTo(math.log(2) / 0.7, 1e-4));
      expect(solution.sensitivities!.last[0][0], closeTo(-tRoot * 0.5, 1e-4));
    });

    test('is null without ForwardSensitivity', () {
      final solver = CvodeSolver(
        t0: 0,
        y0: [1],
        rhs: (t, y, ydot) => ydot[0] = -y[0],
      );
      addTearDown(solver.dispose);
      expect(solver.integrate([1]).sensitivities, isNull);
      expect(solver.sensitivity, isNull);
      expect(solver.getSensitivities, throwsStateError);
    });

    test('rethrows errors of the sensitivity right-hand side', () {
      expect(
        () => solveOde(
          t0: 0,
          y0: [1],
          tEval: [1],
          rhs: (t, y, ydot) => ydot[0] = -y[0],
          sensitivity: ForwardSensitivity(
            parameters: [1],
            rhs: (t, y, ydot, index, s, sdot) => throw StateError('boom'),
          ),
        ),
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'boom')),
      );
    });

    test('validates its arguments', () {
      expect(() => ForwardSensitivity(parameters: []), throwsArgumentError);
      expect(
        () => ForwardSensitivity(parameters: [double.nan]),
        throwsArgumentError,
      );
      expect(
        () => ForwardSensitivity(parameters: [1], parameterScales: [0]),
        throwsArgumentError,
      );
      expect(
        () => ForwardSensitivity(parameters: [1], parameterScales: [1, 2]),
        throwsArgumentError,
      );
      expect(
        () => ForwardSensitivity(
          parameters: [1, 2],
          initialSensitivities: [
            [0],
          ],
        ),
        throwsArgumentError,
      );
      expect(
        () => CvodeSolver(
          t0: 0,
          y0: [1, 2],
          rhs: (t, y, ydot) {},
          sensitivity: ForwardSensitivity(
            parameters: [1],
            initialSensitivities: [
              [0],
            ],
          ),
        ),
        throwsArgumentError,
      );
    });
  });
}
