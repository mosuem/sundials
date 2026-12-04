// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

@Tags(['tier2'])
library;

import 'dart:ffi' as ffi;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:sundials_solvers/ffi.dart' as raw;
import 'package:sundials_solvers/sundials_solvers.dart';
import 'package:test/test.dart';

import 'helpers/assertions.dart';
import 'helpers/oracle_client.dart';

typedef _NativeCvRhsFn =
    ffi.Int Function(
      raw.sunrealtype t,
      raw.N_Vector y,
      raw.N_Vector ydot,
      ffi.Pointer<ffi.Void> userData,
    );

typedef _NativeCvSensRhsFn =
    ffi.Int Function(
      ffi.Int ns,
      raw.sunrealtype t,
      raw.N_Vector y,
      raw.N_Vector ydot,
      ffi.Pointer<raw.N_Vector> yS,
      ffi.Pointer<raw.N_Vector> ySdot,
      ffi.Pointer<ffi.Void> userData,
      raw.N_Vector tmp1,
      raw.N_Vector tmp2,
    );

void main() {
  OracleClient? oracle;

  setUpAll(() async {
    oracle = await OracleClient.tryStart();
  });

  tearDownAll(() async {
    await oracle?.close();
  });

  group('Tier 2: Oregonator stiff chemical oscillator', () {
    const s = 77.27;
    const w = 0.161;
    const q = 8.375e-6;
    const y0 = [1.0, 2.0, 3.0];
    // Sample across two oscillation cycles (T ~ 303s) on well-resolved regions
    // before and after the sharp ignition spikes (~t=21s and ~t=326s).
    const tEval = [1.0, 10.0, 50.0, 150.0, 300.0, 350.0, 360.0];

    void oregonatorRhs(double t, Float64List y, Float64List ydot) {
      final y0v = y[0];
      final y1v = y[1];
      final y2v = y[2];
      ydot[0] = s * (y1v - y0v * y1v + y0v - q * y0v * y0v);
      ydot[1] = (-y1v - y0v * y1v + y2v) / s;
      ydot[2] = w * (y0v - y2v);
    }

    void oregonatorJac(
      double t,
      Float64List y,
      Float64List fy,
      DenseJacobianView jac,
    ) {
      final y0v = y[0];
      final y1v = y[1];
      jac.set(0, 0, s * (-y1v + 1.0 - 2.0 * q * y0v));
      jac.set(0, 1, s * (1.0 - y0v));
      jac.set(0, 2, 0.0);
      jac.set(1, 0, -y1v / s);
      jac.set(1, 1, (-1.0 - y0v) / s);
      jac.set(1, 2, 1.0 / s);
      jac.set(2, 0, w);
      jac.set(2, 1, 0.0);
      jac.set(2, 2, -w);
    }

    test('CVODE BDF (FD & analytical Jac) and ARKODE implicit preserve '
        'positivity, oscillate, agree, and match SciPy Radau', () async {
      final cvAn = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        method: CvodeMethod.bdf,
        rtol: 1e-9,
        atol: 1e-11,
        maxSteps: 50000,
        rhs: oregonatorRhs,
        denseJac: oregonatorJac,
      );

      final cvFd = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        method: CvodeMethod.bdf,
        rtol: 1e-9,
        atol: 1e-11,
        maxSteps: 50000,
        rhs: oregonatorRhs,
      );

      final arkImp = solveArkode(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        mode: ArkodeMode.implicit,
        rtol: 1e-9,
        atol: 1e-11,
        maxSteps: 50000,
        fImplicit: oregonatorRhs,
        denseJac: oregonatorJac,
      );

      // Positivity of all three chemical concentrations across all snapshots.
      for (var k = 0; k < tEval.length; k++) {
        for (var i = 0; i < 3; i++) {
          expect(
            cvAn.y[k][i],
            greaterThan(0.0),
            reason: 'CVODE analytical y[$i] > 0 at t=${tEval[k]}',
          );
          expect(
            arkImp.y[k][i],
            greaterThan(0.0),
            reason: 'ARKODE implicit y[$i] > 0 at t=${tEval[k]}',
          );
        }
      }

      // Non-trivial stiff oscillatory dynamics: y[1] and y[2] swing by orders
      // of magnitude across the cycle, and y[0] exhibits both rising and
      // falling phases.
      var minY1 = double.infinity;
      var maxY1 = double.negativeInfinity;
      var minY2 = double.infinity;
      var maxY2 = double.negativeInfinity;
      var hasIncrease = false;
      var hasDecrease = false;
      for (var k = 0; k < tEval.length; k++) {
        final v0 = cvAn.y[k][0];
        final v1 = cvAn.y[k][1];
        final v2 = cvAn.y[k][2];
        if (v1 < minY1) minY1 = v1;
        if (v1 > maxY1) maxY1 = v1;
        if (v2 < minY2) minY2 = v2;
        if (v2 > maxY2) maxY2 = v2;
        if (k > 0) {
          if (v0 > cvAn.y[k - 1][0]) hasIncrease = true;
          if (v0 < cvAn.y[k - 1][0]) hasDecrease = true;
        }
      }
      expect(maxY1 / minY1, greaterThan(100.0));
      expect(maxY2 / minY2, greaterThan(100.0));
      expect(hasIncrease, isTrue);
      expect(hasDecrease, isTrue);

      // Solver-to-solver agreement.
      expectCloseTrajectory(
        cvFd.y,
        cvAn.y,
        times: tEval,
        rtol: 1e-4,
        atol: 1e-6,
        reason: 'Oregonator CVODE FD vs analytical Jac',
      );
      expectCloseTrajectory(
        arkImp.y,
        cvAn.y,
        times: tEval,
        rtol: 1e-4,
        atol: 1e-6,
        reason: 'Oregonator ARKODE implicit vs CVODE analytical Jac',
      );

      // Differential verification against SciPy Radau when oracle is available.
      final client = oracle;
      if (client != null) {
        final ref = await client.solveIvp(
          system: 'oregonator',
          y0: y0,
          tEval: tEval,
          params: {'s': s, 'w': w, 'q': q},
          method: 'Radau',
          rtol: 1e-10,
          atol: 1e-12,
        );
        expectCloseTrajectory(
          cvAn.y,
          ref.y,
          times: tEval,
          rtol: 1e-4,
          atol: 1e-6,
          reason: 'Oregonator CVODE analytical vs SciPy Radau',
        );
        expectCloseTrajectory(
          arkImp.y,
          ref.y,
          times: tEval,
          rtol: 1e-4,
          atol: 1e-6,
          reason: 'Oregonator ARKODE implicit vs SciPy Radau',
        );
      }
    });
  });

  group('Tier 2: CVODES forward sensitivity (raw FFI)', () {
    test('CVodeSensInit matches analytical y(t)=exp(-kt) and '
        's(t)=-t*exp(-kt) to < 1e-8', () {
      const k = 0.7;
      const tEval = [0.5, 1.0, 2.0, 4.0, 8.0];
      const nEq = 1;
      const nSens = 1;

      final ctx = SundialsContext();
      final memCell = calloc<ffi.Pointer<ffi.Void>>();
      final tRetPtr = calloc<raw.sunrealtype>();
      final abstolSPtr = calloc<raw.sunrealtype>(nSens);

      raw.N_Vector y = ffi.nullptr;
      ffi.Pointer<raw.N_Vector> yS = ffi.nullptr;
      raw.SUNMatrix mat = ffi.nullptr;
      raw.SUNLinearSolver ls = ffi.nullptr;
      ffi.NativeCallable<_NativeCvRhsFn>? rhsCallable;
      ffi.NativeCallable<_NativeCvSensRhsFn>? sensCallable;
      var sensInitialized = false;

      try {
        y = raw.N_VNew_Serial(nEq, ctx.pointer);
        expect(y, isNot(equals(ffi.nullptr)));
        raw.N_VGetArrayPointer(y)[0] = 1.0;

        final mem = raw.CVodeCreate(raw.CV_BDF, ctx.pointer);
        expect(mem, isNot(equals(ffi.nullptr)));
        memCell.value = mem;

        rhsCallable = ffi.NativeCallable<_NativeCvRhsFn>.isolateLocal((
          double t,
          raw.N_Vector yVec,
          raw.N_Vector ydotVec,
          ffi.Pointer<ffi.Void> userData,
        ) {
          final yVal = raw.N_VGetArrayPointer(yVec)[0];
          raw.N_VGetArrayPointer(ydotVec)[0] = -k * yVal;
          return 0;
        }, exceptionalReturn: -1);

        expect(
          raw.CVodeInit(mem, rhsCallable.nativeFunction, 0.0, y),
          equals(raw.CV_SUCCESS),
        );
        expect(
          raw.CVodeSStolerances(mem, 1e-11, 1e-13),
          equals(raw.CV_SUCCESS),
        );

        mat = raw.SUNDenseMatrix(nEq, nEq, ctx.pointer);
        ls = raw.SUNLinSol_Dense(y, mat, ctx.pointer);
        expect(raw.CVodeSetLinearSolver(mem, ls, mat), equals(raw.CV_SUCCESS));

        // Forward sensitivity: s' = -k*s - y, s(0) = 0.
        yS = raw.N_VCloneVectorArray(nSens, y);
        expect(yS, isNot(equals(ffi.nullptr)));
        raw.N_VGetArrayPointer(yS[0])[0] = 0.0;

        sensCallable = ffi.NativeCallable<_NativeCvSensRhsFn>.isolateLocal((
          int ns,
          double t,
          raw.N_Vector yVec,
          raw.N_Vector ydotVec,
          ffi.Pointer<raw.N_Vector> ySVec,
          ffi.Pointer<raw.N_Vector> ySdotVec,
          ffi.Pointer<ffi.Void> userData,
          raw.N_Vector tmp1,
          raw.N_Vector tmp2,
        ) {
          final yVal = raw.N_VGetArrayPointer(yVec)[0];
          final sVal = raw.N_VGetArrayPointer(ySVec[0])[0];
          raw.N_VGetArrayPointer(ySdotVec[0])[0] = -k * sVal - yVal;
          return 0;
        }, exceptionalReturn: -1);

        expect(
          raw.CVodeSensInit(
            mem,
            nSens,
            raw.CV_SIMULTANEOUS,
            sensCallable.nativeFunction,
            yS,
          ),
          equals(raw.CV_SUCCESS),
        );
        sensInitialized = true;

        abstolSPtr[0] = 1e-13;
        expect(
          raw.CVodeSensSStolerances(mem, 1e-11, abstolSPtr),
          equals(raw.CV_SUCCESS),
        );

        for (final tTarget in tEval) {
          expect(
            raw.CVode(mem, tTarget, y, tRetPtr, raw.CV_NORMAL),
            equals(raw.CV_SUCCESS),
          );
          expect(raw.CVodeGetSens(mem, tRetPtr, yS), equals(raw.CV_SUCCESS));

          final yActual = raw.N_VGetArrayPointer(y)[0];
          final sActual = raw.N_VGetArrayPointer(yS[0])[0];
          final expKt = math.exp(-k * tTarget);
          final yExact = expKt;
          final sExact = -tTarget * expKt;

          expectCloseScalar(
            yActual,
            yExact,
            rtol: 0.0,
            atol: 1e-8,
            reason: 'CVODES state y($tTarget)',
          );
          expectCloseScalar(
            sActual,
            sExact,
            rtol: 0.0,
            atol: 1e-8,
            reason: 'CVODES sensitivity dy/dk($tTarget)',
          );
        }
      } finally {
        if (sensInitialized && memCell.value != ffi.nullptr) {
          raw.CVodeSensFree(memCell.value);
        }
        if (memCell.value != ffi.nullptr) {
          raw.CVodeFree(memCell);
        }
        if (ls != ffi.nullptr) {
          raw.SUNLinSolFree(ls);
        }
        if (mat != ffi.nullptr) {
          raw.SUNMatDestroy(mat);
        }
        if (yS != ffi.nullptr) {
          raw.N_VDestroyVectorArray(yS, nSens);
        }
        if (y != ffi.nullptr) {
          raw.N_VDestroy(y);
        }
        sensCallable?.close();
        rhsCallable?.close();
        calloc.free(abstolSPtr);
        calloc.free(tRetPtr);
        calloc.free(memCell);
        ctx.dispose();
      }
    });
  });

  group('Tier 2: Tolerance convergence order', () {
    const tEval = [1.0, 2.5, 5.0, 2.0 * math.pi, 10.0];
    const rtols = [1e-4, 1e-6, 1e-8, 1e-10];

    void harmonicRhs(double t, Float64List y, Float64List ydot) {
      ydot[0] = y[1];
      ydot[1] = -y[0];
    }

    double maxTrajectoryError(List<Float64List> yTraj) {
      var worst = 0.0;
      for (var k = 0; k < tEval.length; k++) {
        final t = tEval[k];
        final err = maxAbsDiff(yTraj[k], [math.cos(t), -math.sin(t)]);
        if (err > worst) {
          worst = err;
        }
      }
      return worst;
    }

    test('CVODE Adams and ARKODE explicit errors decrease strictly as '
        'tolerances tighten and reach < 1e-9 at 1e-10', () {
      final cvErrors = <double>[];
      final arkErrors = <double>[];

      for (final rtol in rtols) {
        final atol = rtol * 1e-2;
        final cvSol = solveOde(
          t0: 0.0,
          y0: const [1.0, 0.0],
          tEval: tEval,
          method: CvodeMethod.adams,
          rtol: rtol,
          atol: atol,
          maxSteps: 50000,
          rhs: harmonicRhs,
        );
        final arkSol = solveArkode(
          t0: 0.0,
          y0: const [1.0, 0.0],
          tEval: tEval,
          mode: ArkodeMode.explicit,
          rtol: rtol,
          atol: atol,
          maxSteps: 50000,
          fExplicit: harmonicRhs,
        );
        cvErrors.add(maxTrajectoryError(cvSol.y));
        arkErrors.add(maxTrajectoryError(arkSol.y));
      }

      for (var i = 0; i < rtols.length - 1; i++) {
        expect(
          cvErrors[i + 1],
          lessThan(cvErrors[i]),
          reason:
              'CVODE Adams error should decrease from rtol=${rtols[i]} '
              '(${cvErrors[i]}) to rtol=${rtols[i + 1]} (${cvErrors[i + 1]})',
        );
        expect(
          arkErrors[i + 1],
          lessThan(arkErrors[i]),
          reason:
              'ARKODE explicit error should decrease from rtol=${rtols[i]} '
              '(${arkErrors[i]}) to rtol=${rtols[i + 1]} (${arkErrors[i + 1]})',
        );
      }

      expect(cvErrors.last, lessThan(1e-9));
      expect(arkErrors.last, lessThan(1e-9));
    });
  });

  group('Tier 2: Forward-backward reversibility', () {
    test('Lotka-Volterra forward 0->5 then backward 5->0 recovers y0 '
        'to < 1e-7 with CVODE Adams', () {
      const alpha = 1.5;
      const beta = 1.0;
      const gamma = 3.0;
      const delta = 1.0;
      const y0 = [10.0, 5.0];

      void lvRhs(double t, Float64List y, Float64List ydot) {
        final u = y[0];
        final v = y[1];
        ydot[0] = alpha * u - beta * u * v;
        ydot[1] = delta * u * v - gamma * v;
      }

      final forward = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: const [1.0, 2.5, 5.0],
        method: CvodeMethod.adams,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 20000,
        rhs: lvRhs,
      );

      final yAt5 = forward.y.last;
      expect(maxAbsDiff(yAt5, y0), greaterThan(0.5));

      final backward = solveOde(
        t0: 5.0,
        y0: yAt5,
        tEval: const [2.5, 1.0, 0.0],
        method: CvodeMethod.adams,
        rtol: 1e-10,
        atol: 1e-12,
        maxSteps: 20000,
        rhs: lvRhs,
      );

      final recoveredY0 = backward.y.last;
      expect(maxAbsDiff(recoveredY0, y0), lessThan(1e-7));
      expectCloseVector(
        recoveredY0,
        y0,
        rtol: 0.0,
        atol: 1e-7,
        reason: 'Lotka-Volterra forward-backward reversibility',
      );
    });
  });

  group('Tier 2: High-level vs raw-FFI exact parity', () {
    test('Van der Pol (mu=10) matches between solveOde and raw CVode* FFI '
        'to < 1e-14', () {
      const mu = 10.0;
      const y0 = [2.0, 0.0];
      const tEval = [2.0, 5.0, 10.0, 20.0];
      const rtol = 1e-9;
      const atol = 1e-11;
      const maxSteps = 5000;

      final highLevel = solveOde(
        t0: 0.0,
        y0: y0,
        tEval: tEval,
        method: CvodeMethod.bdf,
        rtol: rtol,
        atol: atol,
        maxSteps: maxSteps,
        rhs: (t, y, ydot) {
          final y0v = y[0];
          final y1v = y[1];
          ydot[0] = y1v;
          ydot[1] = mu * (1.0 - y0v * y0v) * y1v - y0v;
        },
      );

      final ctx = SundialsContext();
      final memCell = calloc<ffi.Pointer<ffi.Void>>();
      final tRetPtr = calloc<raw.sunrealtype>();
      raw.N_Vector yVec = ffi.nullptr;
      raw.SUNMatrix mat = ffi.nullptr;
      raw.SUNLinearSolver ls = ffi.nullptr;
      ffi.NativeCallable<_NativeCvRhsFn>? rhsCallable;

      try {
        yVec = raw.N_VNew_Serial(2, ctx.pointer);
        raw.N_VGetArrayPointer(yVec).asTypedList(2).setAll(0, y0);

        final mem = raw.CVodeCreate(raw.CV_BDF, ctx.pointer);
        memCell.value = mem;

        rhsCallable = ffi.NativeCallable<_NativeCvRhsFn>.isolateLocal((
          double t,
          raw.N_Vector y,
          raw.N_Vector ydot,
          ffi.Pointer<ffi.Void> userData,
        ) {
          final yView = raw.N_VGetArrayPointer(y).asTypedList(2);
          final ydView = raw.N_VGetArrayPointer(ydot).asTypedList(2);
          final y0v = yView[0];
          final y1v = yView[1];
          ydView[0] = y1v;
          ydView[1] = mu * (1.0 - y0v * y0v) * y1v - y0v;
          return 0;
        }, exceptionalReturn: -1);

        expect(
          raw.CVodeInit(mem, rhsCallable.nativeFunction, 0.0, yVec),
          equals(raw.CV_SUCCESS),
        );
        expect(raw.CVodeSStolerances(mem, rtol, atol), equals(raw.CV_SUCCESS));

        mat = raw.SUNDenseMatrix(2, 2, ctx.pointer);
        ls = raw.SUNLinSol_Dense(yVec, mat, ctx.pointer);
        expect(raw.CVodeSetLinearSolver(mem, ls, mat), equals(raw.CV_SUCCESS));
        expect(raw.CVodeSetMaxNumSteps(mem, maxSteps), equals(raw.CV_SUCCESS));

        final rawTrajectory = <Float64List>[];
        for (final tTarget in tEval) {
          expect(
            raw.CVode(mem, tTarget, yVec, tRetPtr, raw.CV_NORMAL),
            equals(raw.CV_SUCCESS),
          );
          rawTrajectory.add(
            Float64List.fromList(raw.N_VGetArrayPointer(yVec).asTypedList(2)),
          );
        }

        for (var k = 0; k < tEval.length; k++) {
          expect(
            maxAbsDiff(highLevel.y[k], rawTrajectory[k]),
            lessThan(1e-14),
            reason: 'High-level vs raw FFI parity at t=${tEval[k]}',
          );
        }
      } finally {
        if (memCell.value != ffi.nullptr) {
          raw.CVodeFree(memCell);
        }
        if (ls != ffi.nullptr) {
          raw.SUNLinSolFree(ls);
        }
        if (mat != ffi.nullptr) {
          raw.SUNMatDestroy(mat);
        }
        if (yVec != ffi.nullptr) {
          raw.N_VDestroy(yVec);
        }
        rhsCallable?.close();
        calloc.free(tRetPtr);
        calloc.free(memCell);
        ctx.dispose();
      }
    });
  });

  group('Tier 2: Multi-root direction and stopOnRoot', () {
    void harmonicRhs(double t, Float64List y, Float64List ydot) {
      ydot[0] = y[1];
      ydot[1] = -y[0];
    }

    void dualRootFn(double t, Float64List y, Float64List gout) {
      gout[0] = y[0]; // cos(t): crosses 0 at pi/2 (-1) and 3*pi/2 (+1)
      gout[1] = y[1]; // -sin(t): crosses 0 at pi (+1) and 2*pi (-1)
    }

    test('detects 4 alternating root crossings at pi/2, pi, 3*pi/2, 2*pi '
        'with exact signs and stops at pi/2 when stopOnRoot is true', () {
      // Extend just past 2*pi so the root at t = 2*pi is strictly interior
      // and never clipped by floating-point truncation of the endpoint.
      const tEnd = 2.0 * math.pi + 1e-2;
      final sol = solveOde(
        t0: 0.0,
        y0: const [1.0, 0.0],
        tEval: const [tEnd],
        method: CvodeMethod.adams,
        rtol: 1e-10,
        atol: 1e-12,
        rhs: harmonicRhs,
        rootCount: 2,
        rootFn: dualRootFn,
      );

      expect(sol.events.length, equals(4));

      const expectedTimes = [
        0.5 * math.pi,
        math.pi,
        1.5 * math.pi,
        2.0 * math.pi,
      ];
      const expectedRoots = [
        [-1, 0],
        [0, 1],
        [1, 0],
        [0, -1],
      ];

      for (var i = 0; i < 4; i++) {
        final ev = sol.events[i];
        expectCloseScalar(
          ev.t,
          expectedTimes[i],
          rtol: 1e-8,
          atol: 1e-9,
          reason: 'Root event $i time',
        );
        expect(
          ev.rootsFound,
          equals(expectedRoots[i]),
          reason: 'Root event $i indices and crossing sign',
        );
      }

      // With stopOnRoot: true, integration halts at the very first root (pi/2).
      final stopped = solveOde(
        t0: 0.0,
        y0: const [1.0, 0.0],
        tEval: const [tEnd],
        method: CvodeMethod.adams,
        rtol: 1e-10,
        atol: 1e-12,
        rhs: harmonicRhs,
        rootCount: 2,
        rootFn: dualRootFn,
        stopOnRoot: true,
      );

      expect(stopped.events.length, equals(1));
      expect(stopped.t.length, equals(1));
      expectCloseScalar(
        stopped.events.single.t,
        0.5 * math.pi,
        rtol: 1e-8,
        atol: 1e-9,
        reason: 'stopOnRoot event time',
      );
      expect(stopped.events.single.rootsFound, equals(const [-1, 0]));
      expectCloseScalar(
        stopped.t.single,
        stopped.events.single.t,
        rtol: 0.0,
        atol: 1e-15,
        reason: 'stopOnRoot final output time matches root time',
      );
      expect(stopped.y.single[0].abs(), lessThan(1e-9));
      expectCloseScalar(stopped.y.single[1], -1.0, rtol: 1e-8, atol: 1e-9);
    });
  });

  group('Tier 2: Boundary conditions and error-path conformance', () {
    void decayRhs(double t, Float64List y, Float64List ydot) {
      ydot[0] = -y[0];
    }

    test('trivial zero-span tEval = [t0] returns y0 with 0 steps', () {
      final cvSol = solveOde(
        t0: 1.5,
        y0: const [2.5, -3.25],
        tEval: const [1.5],
        rhs: (t, y, ydot) {
          ydot[0] = -y[0];
          ydot[1] = -2.0 * y[1];
        },
      );
      expect(cvSol.t, equals(const [1.5]));
      expect(cvSol.y.length, equals(1));
      expect(cvSol.y.single, equals(const [2.5, -3.25]));
      expect(cvSol.stats.numSteps, equals(0));

      final arkSol = solveArkode(
        t0: 1.5,
        y0: const [2.5, -3.25],
        tEval: const [1.5],
        mode: ArkodeMode.explicit,
        fExplicit: (t, y, ydot) {
          ydot[0] = -y[0];
          ydot[1] = -2.0 * y[1];
        },
      );
      expect(arkSol.t, equals(const [1.5]));
      expect(arkSol.y.single, equals(const [2.5, -3.25]));
      expect(arkSol.stats.numSteps, equals(0));
    });

    test(
      'non-monotonic, empty, NaN, and Infinity tEval throw ArgumentError',
      () {
        const invalidTEvals = <List<double>>[
          [],
          [1.0, 0.5],
          [1.0, 1.0],
          [0.5, 1.0, 0.8],
          [double.nan],
          [0.5, double.nan],
          [double.infinity],
          [double.negativeInfinity],
          [-0.5, 0.5],
        ];

        for (final badTEval in invalidTEvals) {
          expect(
            () => solveOde(
              t0: 0.0,
              y0: const [1.0],
              tEval: badTEval,
              rhs: decayRhs,
            ),
            throwsArgumentError,
            reason: 'Expected ArgumentError for tEval=$badTEval',
          );
        }
      },
    );

    test('negative, NaN, and Infinity tolerances throw ArgumentError', () {
      expect(
        () => solveOde(
          t0: 0.0,
          y0: const [1.0],
          tEval: const [1.0],
          rtol: -1e-6,
          rhs: decayRhs,
        ),
        throwsArgumentError,
      );
      expect(
        () => solveOde(
          t0: 0.0,
          y0: const [1.0],
          tEval: const [1.0],
          rtol: double.nan,
          rhs: decayRhs,
        ),
        throwsArgumentError,
      );
      expect(
        () => solveOde(
          t0: 0.0,
          y0: const [1.0],
          tEval: const [1.0],
          rtol: double.infinity,
          rhs: decayRhs,
        ),
        throwsArgumentError,
      );
      expect(
        () => solveOde(
          t0: 0.0,
          y0: const [1.0],
          tEval: const [1.0],
          atol: -1e-9,
          rhs: decayRhs,
        ),
        throwsArgumentError,
      );
      expect(
        () => solveOde(
          t0: 0.0,
          y0: const [1.0],
          tEval: const [1.0],
          atol: double.nan,
          rhs: decayRhs,
        ),
        throwsArgumentError,
      );
      expect(
        () => solveOde(
          t0: 0.0,
          y0: const [1.0],
          tEval: const [1.0],
          atolVector: const [-1e-9],
          rhs: decayRhs,
        ),
        throwsArgumentError,
      );
      expect(
        () => solveOde(
          t0: 0.0,
          y0: const [1.0],
          tEval: const [1.0],
          atolVector: const [double.nan],
          rhs: decayRhs,
        ),
        throwsArgumentError,
      );
    });

    test('maxSteps: 2 on stiff Van der Pol throws SundialsException and '
        'disposes cleanly', () {
      const mu = 100.0;
      final solver = CvodeSolver(
        t0: 0.0,
        y0: const [2.0, 0.0],
        method: CvodeMethod.bdf,
        rtol: 1e-8,
        atol: 1e-10,
        maxSteps: 2,
        rhs: (t, y, ydot) {
          final y0v = y[0];
          final y1v = y[1];
          ydot[0] = y1v;
          ydot[1] = mu * (1.0 - y0v * y0v) * y1v - y0v;
        },
      );

      try {
        expect(
          () => solver.integrate(const [100.0]),
          throwsA(
            isA<SundialsException>()
                .having((e) => e.solver, 'solver', equals('CVODE'))
                .having((e) => e.message, 'message', isNotEmpty)
                .having((e) => e.toString(), 'toString()', isNotEmpty),
          ),
        );
      } finally {
        solver.dispose();
      }
      expect(solver.isDisposed, isTrue);
      // Idempotent second dispose does not crash.
      solver.dispose();
    });

    test(
      'non-negativity constraints keep decaying exponential strictly >= 0',
      () {
        const rate = 5.0;
        const tEval = [0.2, 0.5, 1.0, 2.0, 4.0, 8.0];
        final sol = solveOde(
          t0: 0.0,
          y0: const [1.0],
          tEval: tEval,
          method: CvodeMethod.bdf,
          rtol: 1e-8,
          atol: 1e-12,
          constraints: Float64List.fromList([1.0]),
          rhs: (t, y, ydot) => ydot[0] = -rate * y[0],
        );

        for (var k = 0; k < tEval.length; k++) {
          expect(
            sol.y[k][0],
            greaterThanOrEqualTo(0.0),
            reason:
                'Constrained decaying exponential must remain >= 0 at '
                't=${tEval[k]}',
          );
          expectCloseScalar(
            sol.y[k][0],
            math.exp(-rate * tEval[k]),
            rtol: 1e-5,
            atol: 1e-9,
            reason: 'Constrained exponential accuracy at t=${tEval[k]}',
          );
        }
      },
    );

    test('repeated creation and disposal stress loop (50 iterations of '
        'CVODE, ARKODE, IDA, KINSOL) completes cleanly', () {
      for (var iter = 0; iter < 50; iter++) {
        final rate = 1.0 + 0.02 * iter;

        final cv = CvodeSolver(
          t0: 0.0,
          y0: const [1.0],
          rhs: (t, y, ydot) => ydot[0] = -rate * y[0],
          rtol: 1e-8,
          atol: 1e-10,
        );
        try {
          final sol = cv.integrate(const [0.5]);
          expectCloseScalar(
            sol.y.single[0],
            math.exp(-0.5 * rate),
            rtol: 1e-5,
            atol: 1e-7,
          );
        } finally {
          cv.dispose();
        }
        expect(cv.isDisposed, isTrue);

        final ark = ArkodeSolver(
          t0: 0.0,
          y0: const [1.0],
          mode: ArkodeMode.explicit,
          fExplicit: (t, y, ydot) => ydot[0] = -rate * y[0],
          rtol: 1e-8,
          atol: 1e-10,
        );
        try {
          final sol = ark.integrate(const [0.5]);
          expectCloseScalar(
            sol.y.single[0],
            math.exp(-0.5 * rate),
            rtol: 1e-5,
            atol: 1e-7,
          );
        } finally {
          ark.dispose();
        }
        expect(ark.isDisposed, isTrue);

        final ida = IdaSolver(
          t0: 0.0,
          y0: const [1.0, 2.0],
          yp0: [-rate, -2.0 * rate],
          residual: (t, y, yp, r) {
            r[0] = yp[0] + rate * y[0];
            r[1] = y[1] - 2.0 * y[0];
          },
          variableIds: Float64List.fromList([1.0, 0.0]),
          suppressAlgebraicError: true,
          rtol: 1e-8,
          atol: 1e-10,
        );
        try {
          final sol = ida.integrate(const [0.5]);
          final expected = math.exp(-0.5 * rate);
          expectCloseVector(
            sol.y.single,
            [expected, 2.0 * expected],
            rtol: 1e-5,
            atol: 1e-7,
          );
        } finally {
          ida.dispose();
        }
        expect(ida.isDisposed, isTrue);

        final kin = KinsolSolver(
          size: 1,
          system: (u, f) => f[0] = u[0] * u[0] - (rate + 1.0),
          funcNormTol: 1e-12,
        );
        try {
          final sol = kin.solve(const [1.5]);
          expectCloseScalar(
            sol.u[0],
            math.sqrt(rate + 1.0),
            rtol: 1e-9,
            atol: 1e-10,
          );
        } finally {
          kin.dispose();
        }
        expect(kin.isDisposed, isTrue);
      }
    });
  });
}
