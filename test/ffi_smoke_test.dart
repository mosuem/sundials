// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';
import 'package:sundials_solvers/ffi.dart';
import 'package:test/test.dart';

/// Exact IEEE-754 double value of `exp(-1.0)`.
const double _expMinusOne = 0.36787944117144233;

void main() {
  group('ABI sizes and SUNDIALS constants', () {
    test('double-precision real and 64-bit index ABI sizes', () {
      expect(ffi.sizeOf<sunrealtype>(), equals(8));
      expect(ffi.sizeOf<sunindextype>(), equals(8));
    });

    test('core, CVODES, ARKODE, IDAS, and KINSOL constants match headers', () {
      expect(SUN_COMM_NULL, equals(0));
      expect(SUNTRUE, equals(1));
      expect(SUNFALSE, equals(0));
      expect(SUNErrCode_.SUN_SUCCESS, equals(0));

      expect(CV_ADAMS, equals(1));
      expect(CV_BDF, equals(2));
      expect(CV_NORMAL, equals(1));
      expect(CV_SUCCESS, equals(0));

      expect(ARK_NORMAL, equals(1));
      expect(ARK_SUCCESS, equals(0));

      expect(IDA_NORMAL, equals(1));
      expect(IDA_SUCCESS, equals(0));

      expect(KIN_NONE, equals(0));
      expect(KIN_LINESEARCH, equals(1));
      expect(KIN_PICARD, equals(2));
      expect(KIN_FP, equals(3));
      expect(KIN_SUCCESS, equals(0));
    });
  });

  group('SUNDIALS version and SUNContext lifecycle', () {
    test('SUNDIALSGetVersion and SUNDIALSGetVersionNumber report 7.9.0', () {
      using((arena) {
        final versionBuf = arena<ffi.Char>(64);
        final rcStr = SUNDIALSGetVersion(versionBuf, 64);
        expect(rcStr, equals(SUNErrCode_.SUN_SUCCESS));
        final versionStr = versionBuf.cast<Utf8>().toDartString();
        expect(versionStr, startsWith('7.9.0'));

        final major = arena<ffi.Int>();
        final minor = arena<ffi.Int>();
        final patch = arena<ffi.Int>();
        final labelBuf = arena<ffi.Char>(32);
        final rcNum = SUNDIALSGetVersionNumber(
          major,
          minor,
          patch,
          labelBuf,
          32,
        );
        expect(rcNum, equals(SUNErrCode_.SUN_SUCCESS));
        expect(major.value, equals(7));
        expect(minor.value, equals(9));
        expect(patch.value, equals(0));
      });
    });

    test(
      'SUNContext_Create / SUNContext_Free and custom SUNErrHandlerFn work',
      () {
        using((arena) {
          final ctxPtr = arena<SUNContext>();
          expect(
            SUNContext_Create(SUN_COMM_NULL, ctxPtr),
            equals(SUNErrCode_.SUN_SUCCESS),
          );
          final ctx = ctxPtr.value;
          expect(ctx, isNot(equals(ffi.nullptr)));

          var handlerCalls = 0;
          var lastErrCode = 0;
          var lastFunc = '';
          var lastMsg = '';

          void onError(
            int line,
            ffi.Pointer<ffi.Char> func,
            ffi.Pointer<ffi.Char> file,
            ffi.Pointer<ffi.Char> msg,
            int errCode,
            ffi.Pointer<ffi.Void> userData,
            SUNContext errCtx,
          ) {
            handlerCalls++;
            lastErrCode = errCode;
            if (func != ffi.nullptr) {
              lastFunc = func.cast<Utf8>().toDartString();
            }
            if (msg != ffi.nullptr) {
              lastMsg = msg.cast<Utf8>().toDartString();
            }
          }

          final errCallable =
              ffi.NativeCallable<SUNErrHandlerFnFunction>.isolateLocal(onError);
          try {
            // Clear default logging handler so the intentional error does not
            // print noise to stderr.
            expect(
              SUNContext_ClearErrHandlers(ctx),
              equals(SUNErrCode_.SUN_SUCCESS),
            );
            expect(
              SUNContext_PushErrHandler(
                ctx,
                errCallable.nativeFunction,
                ffi.nullptr,
              ),
              equals(SUNErrCode_.SUN_SUCCESS),
            );

            // Trigger an intentional invalid-length vector allocation error.
            final badVec = N_VNew_Serial(-1, ctx);
            expect(badVec, equals(ffi.nullptr));
            expect(handlerCalls, greaterThanOrEqualTo(1));
            expect(lastErrCode, isNot(equals(SUNErrCode_.SUN_SUCCESS)));
            expect(lastFunc, isNotEmpty);
            expect(lastMsg, isNotEmpty);

            expect(
              SUNContext_PopErrHandler(ctx),
              equals(SUNErrCode_.SUN_SUCCESS),
            );
          } finally {
            errCallable.close();
            expect(SUNContext_Free(ctxPtr), equals(SUNErrCode_.SUN_SUCCESS));
          }
        });
      },
    );
  });

  group('N_Vector serial operations', () {
    test('N_VNew_Serial, N_VMake_Serial, and vector arithmetic work', () {
      using((arena) {
        final ctxPtr = arena<SUNContext>();
        expect(
          SUNContext_Create(SUN_COMM_NULL, ctxPtr),
          equals(SUNErrCode_.SUN_SUCCESS),
        );
        final ctx = ctxPtr.value;

        N_Vector x = ffi.nullptr;
        N_Vector y = ffi.nullptr;
        N_Vector z = ffi.nullptr;
        try {
          x = N_VNew_Serial(4, ctx);
          expect(x, isNot(equals(ffi.nullptr)));
          expect(N_VGetLength(x), equals(4));

          final xPtr = N_VGetArrayPointer(x);
          expect(xPtr, isNot(equals(ffi.nullptr)));
          xPtr.asTypedList(4).setAll(0, const <double>[1.0, -2.0, 3.0, -4.0]);

          // Wrap an arena-allocated buffer without copying via N_VMake_Serial.
          final yBacking = arena<sunrealtype>(4)
            ..asTypedList(4).setAll(0, const <double>[2.0, 4.0, -6.0, 8.0]);
          y = N_VMake_Serial(4, yBacking, ctx);
          expect(y, isNot(equals(ffi.nullptr)));
          expect(N_VGetLength(y), equals(4));
          expect(N_VGetArrayPointer(y).address, equals(yBacking.address));

          z = N_VNew_Serial(4, ctx);
          expect(z, isNot(equals(ffi.nullptr)));

          // z = 2.0 * x = [2, -4, 6, -8]
          N_VScale(2.0, x, z);
          final zList = N_VGetArrayPointer(z).asTypedList(4);
          expect(zList[0], closeTo(2.0, 1e-12));
          expect(zList[1], closeTo(-4.0, 1e-12));
          expect(zList[2], closeTo(6.0, 1e-12));
          expect(zList[3], closeTo(-8.0, 1e-12));
          expect(N_VMaxNorm(z), closeTo(8.0, 1e-12));

          // z = 1.0 * x - 0.5 * y = [0, -4, 6, -8]
          N_VLinearSum(1.0, x, -0.5, y, z);
          expect(zList[0], closeTo(0.0, 1e-12));
          expect(zList[1], closeTo(-4.0, 1e-12));
          expect(zList[2], closeTo(6.0, 1e-12));
          expect(zList[3], closeTo(-8.0, 1e-12));
          expect(N_VMaxNorm(z), closeTo(8.0, 1e-12));
        } finally {
          if (z != ffi.nullptr) {
            N_VDestroy(z);
          }
          if (y != ffi.nullptr) {
            N_VDestroy(y);
          }
          if (x != ffi.nullptr) {
            N_VDestroy(x);
          }
          expect(SUNContext_Free(ctxPtr), equals(SUNErrCode_.SUN_SUCCESS));
        }
      });
    });
  });

  group('SUNMatrix dense, banded, and sparse operations', () {
    test('SUNDenseMatrix, SUNBandMatrix, and SUNSparseMatrix lifecycle', () {
      using((arena) {
        final ctxPtr = arena<SUNContext>();
        expect(
          SUNContext_Create(SUN_COMM_NULL, ctxPtr),
          equals(SUNErrCode_.SUN_SUCCESS),
        );
        final ctx = ctxPtr.value;

        SUNMatrix dense = ffi.nullptr;
        SUNMatrix band = ffi.nullptr;
        SUNMatrix sparse = ffi.nullptr;
        try {
          // Dense 3x2 column-major matrix.
          dense = SUNDenseMatrix(3, 2, ctx);
          expect(dense, isNot(equals(ffi.nullptr)));
          expect(SUNDenseMatrix_Rows(dense), equals(3));
          expect(SUNDenseMatrix_Columns(dense), equals(2));

          final col0 = SUNDenseMatrix_Column(dense, 0);
          final col1 = SUNDenseMatrix_Column(dense, 1);
          col0[0] = 1.5;
          col0[2] = -2.5;
          col1[1] = 4.25;
          final denseData = SUNDenseMatrix_Data(dense).asTypedList(6);
          expect(denseData[0], closeTo(1.5, 1e-12));
          expect(denseData[2], closeTo(-2.5, 1e-12));
          expect(denseData[4], closeTo(4.25, 1e-12));

          expect(SUNMatZero(dense), equals(SUNErrCode_.SUN_SUCCESS));
          for (final value in denseData) {
            expect(value, equals(0.0));
          }

          // Banded 4x4 matrix with mu=1, ml=1.
          band = SUNBandMatrix(4, 1, 1, ctx);
          expect(band, isNot(equals(ffi.nullptr)));
          expect(SUNBandMatrix_Rows(band), equals(4));
          expect(SUNBandMatrix_Columns(band), equals(4));
          expect(SUNBandMatrix_UpperBandwidth(band), equals(1));
          expect(SUNBandMatrix_LowerBandwidth(band), equals(1));
          final smu = SUNBandMatrix_StoredUpperBandwidth(band);
          expect(smu, greaterThanOrEqualTo(2));

          // SUNBandMatrix_Column(band, j) points directly to the diagonal entry
          // (offset by s_mu inside the column storage).
          for (var j = 0; j < 4; j++) {
            SUNBandMatrix_Column(band, j)[0] = j + 1.0;
          }
          expect(SUNBandMatrix_Column(band, 2)[0], closeTo(3.0, 1e-12));
          expect(SUNMatZero(band), equals(SUNErrCode_.SUN_SUCCESS));
          for (var j = 0; j < 4; j++) {
            expect(SUNBandMatrix_Column(band, j)[0], equals(0.0));
          }

          // Sparse 3x3 CSC matrix with capacity nnz=4.
          sparse = SUNSparseMatrix(3, 3, 4, SUN_CSC_MAT, ctx);
          expect(sparse, isNot(equals(ffi.nullptr)));
          expect(SUNSparseMatrix_Rows(sparse), equals(3));
          expect(SUNSparseMatrix_Columns(sparse), equals(3));
          expect(SUNSparseMatrix_NNZ(sparse), equals(4));

          final spData = SUNSparseMatrix_Data(sparse).asTypedList(4);
          final spIdxVals = SUNSparseMatrix_IndexValues(sparse).asTypedList(4);
          final spIdxPtrs = SUNSparseMatrix_IndexPointers(
            sparse,
          ).asTypedList(4);
          spData.setAll(0, const <double>[1.0, 2.0, 3.0, 4.0]);
          spIdxVals.setAll(0, const <int>[0, 1, 1, 2]);
          spIdxPtrs.setAll(0, const <int>[0, 2, 3, 4]);
          expect(spData[3], closeTo(4.0, 1e-12));

          expect(SUNMatZero(sparse), equals(SUNErrCode_.SUN_SUCCESS));
          for (final value in spData) {
            expect(value, equals(0.0));
          }
        } finally {
          if (sparse != ffi.nullptr) {
            SUNMatDestroy(sparse);
          }
          if (band != ffi.nullptr) {
            SUNMatDestroy(band);
          }
          if (dense != ffi.nullptr) {
            SUNMatDestroy(dense);
          }
          expect(SUNContext_Free(ctxPtr), equals(SUNErrCode_.SUN_SUCCESS));
        }
      });
    });
  });

  group('Raw solver end-to-end smoke tests', () {
    test('CVODES solves y\' = -y with BDF and SUNLinSol_Dense', () {
      using((arena) {
        final ctxPtr = arena<SUNContext>();
        expect(
          SUNContext_Create(SUN_COMM_NULL, ctxPtr),
          equals(SUNErrCode_.SUN_SUCCESS),
        );
        final ctx = ctxPtr.value;

        int rhsCallback(
          double t,
          N_Vector y,
          N_Vector ydot,
          ffi.Pointer<ffi.Void> userData,
        ) {
          final yData = N_VGetArrayPointer(y);
          final ydotData = N_VGetArrayPointer(ydot);
          ydotData[0] = -yData[0];
          return 0;
        }

        final rhsCallable =
            ffi.NativeCallable<
              ffi.Int Function(
                sunrealtype,
                N_Vector,
                N_Vector,
                ffi.Pointer<ffi.Void>,
              )
            >.isolateLocal(rhsCallback, exceptionalReturn: -1);

        N_Vector y = ffi.nullptr;
        SUNMatrix a = ffi.nullptr;
        SUNLinearSolver ls = ffi.nullptr;
        final cvodeMemPtr = arena<ffi.Pointer<ffi.Void>>();
        cvodeMemPtr.value = ffi.nullptr;

        try {
          y = N_VNew_Serial(1, ctx);
          expect(y, isNot(equals(ffi.nullptr)));
          N_VGetArrayPointer(y)[0] = 1.0;

          final mem = CVodeCreate(CV_BDF, ctx);
          expect(mem, isNot(equals(ffi.nullptr)));
          cvodeMemPtr.value = mem;

          expect(
            CVodeInit(mem, rhsCallable.nativeFunction, 0.0, y),
            equals(CV_SUCCESS),
          );
          expect(CVodeSStolerances(mem, 1e-10, 1e-12), equals(CV_SUCCESS));

          a = SUNDenseMatrix(1, 1, ctx);
          expect(a, isNot(equals(ffi.nullptr)));
          ls = SUNLinSol_Dense(y, a, ctx);
          expect(ls, isNot(equals(ffi.nullptr)));
          expect(CVodeSetLinearSolver(mem, ls, a), equals(CV_SUCCESS));

          final tret = arena<sunrealtype>();
          final flag = CVode(mem, 1.0, y, tret, CV_NORMAL);
          expect(flag, equals(CV_SUCCESS));
          expect(tret.value, closeTo(1.0, 1e-12));
          expect(N_VGetArrayPointer(y)[0], closeTo(_expMinusOne, 1e-8));
        } finally {
          if (cvodeMemPtr.value != ffi.nullptr) {
            CVodeFree(cvodeMemPtr);
          }
          if (ls != ffi.nullptr) {
            SUNLinSolFree(ls);
          }
          if (a != ffi.nullptr) {
            SUNMatDestroy(a);
          }
          if (y != ffi.nullptr) {
            N_VDestroy(y);
          }
          rhsCallable.close();
          expect(SUNContext_Free(ctxPtr), equals(SUNErrCode_.SUN_SUCCESS));
        }
      });
    });

    test('ARKODE ERKStepCreate + ARKodeEvolve solves y\' = -y', () {
      using((arena) {
        final ctxPtr = arena<SUNContext>();
        expect(
          SUNContext_Create(SUN_COMM_NULL, ctxPtr),
          equals(SUNErrCode_.SUN_SUCCESS),
        );
        final ctx = ctxPtr.value;

        int rhsCallback(
          double t,
          N_Vector y,
          N_Vector ydot,
          ffi.Pointer<ffi.Void> userData,
        ) {
          final yData = N_VGetArrayPointer(y);
          final ydotData = N_VGetArrayPointer(ydot);
          ydotData[0] = -yData[0];
          return 0;
        }

        final rhsCallable =
            ffi.NativeCallable<
              ffi.Int Function(
                sunrealtype,
                N_Vector,
                N_Vector,
                ffi.Pointer<ffi.Void>,
              )
            >.isolateLocal(rhsCallback, exceptionalReturn: -1);

        N_Vector y = ffi.nullptr;
        final arkMemPtr = arena<ffi.Pointer<ffi.Void>>();
        arkMemPtr.value = ffi.nullptr;

        try {
          y = N_VNew_Serial(1, ctx);
          expect(y, isNot(equals(ffi.nullptr)));
          N_VGetArrayPointer(y)[0] = 1.0;

          final mem = ERKStepCreate(rhsCallable.nativeFunction, 0.0, y, ctx);
          expect(mem, isNot(equals(ffi.nullptr)));
          arkMemPtr.value = mem;

          expect(ARKodeSStolerances(mem, 1e-10, 1e-12), equals(ARK_SUCCESS));

          final tret = arena<sunrealtype>();
          final flag = ARKodeEvolve(mem, 1.0, y, tret, ARK_NORMAL);
          expect(flag, equals(ARK_SUCCESS));
          expect(tret.value, closeTo(1.0, 1e-12));
          expect(N_VGetArrayPointer(y)[0], closeTo(_expMinusOne, 1e-8));
        } finally {
          if (arkMemPtr.value != ffi.nullptr) {
            ARKodeFree(arkMemPtr);
          }
          if (y != ffi.nullptr) {
            N_VDestroy(y);
          }
          rhsCallable.close();
          expect(SUNContext_Free(ctxPtr), equals(SUNErrCode_.SUN_SUCCESS));
        }
      });
    });

    test('IDAS solves y\' + y = 0 via IDACreate, IDAInit, and IDASolve', () {
      using((arena) {
        final ctxPtr = arena<SUNContext>();
        expect(
          SUNContext_Create(SUN_COMM_NULL, ctxPtr),
          equals(SUNErrCode_.SUN_SUCCESS),
        );
        final ctx = ctxPtr.value;

        int resCallback(
          double t,
          N_Vector yy,
          N_Vector yp,
          N_Vector rr,
          ffi.Pointer<ffi.Void> userData,
        ) {
          final yData = N_VGetArrayPointer(yy);
          final ypData = N_VGetArrayPointer(yp);
          final rData = N_VGetArrayPointer(rr);
          rData[0] = ypData[0] + yData[0];
          return 0;
        }

        final resCallable =
            ffi.NativeCallable<
              ffi.Int Function(
                sunrealtype,
                N_Vector,
                N_Vector,
                N_Vector,
                ffi.Pointer<ffi.Void>,
              )
            >.isolateLocal(resCallback, exceptionalReturn: -1);

        N_Vector yy = ffi.nullptr;
        N_Vector yp = ffi.nullptr;
        SUNMatrix a = ffi.nullptr;
        SUNLinearSolver ls = ffi.nullptr;
        final idaMemPtr = arena<ffi.Pointer<ffi.Void>>();
        idaMemPtr.value = ffi.nullptr;

        try {
          yy = N_VNew_Serial(1, ctx);
          yp = N_VNew_Serial(1, ctx);
          expect(yy, isNot(equals(ffi.nullptr)));
          expect(yp, isNot(equals(ffi.nullptr)));
          N_VGetArrayPointer(yy)[0] = 1.0;
          N_VGetArrayPointer(yp)[0] = -1.0;

          final mem = IDACreate(ctx);
          expect(mem, isNot(equals(ffi.nullptr)));
          idaMemPtr.value = mem;

          expect(
            IDAInit(mem, resCallable.nativeFunction, 0.0, yy, yp),
            equals(IDA_SUCCESS),
          );
          expect(IDASStolerances(mem, 1e-10, 1e-12), equals(IDA_SUCCESS));

          a = SUNDenseMatrix(1, 1, ctx);
          expect(a, isNot(equals(ffi.nullptr)));
          ls = SUNLinSol_Dense(yy, a, ctx);
          expect(ls, isNot(equals(ffi.nullptr)));
          expect(IDASetLinearSolver(mem, ls, a), equals(IDA_SUCCESS));

          final tret = arena<sunrealtype>();
          final flag = IDASolve(mem, 1.0, tret, yy, yp, IDA_NORMAL);
          expect(flag, equals(IDA_SUCCESS));
          expect(tret.value, closeTo(1.0, 1e-12));
          expect(N_VGetArrayPointer(yy)[0], closeTo(_expMinusOne, 1e-8));
          expect(N_VGetArrayPointer(yp)[0], closeTo(-_expMinusOne, 1e-7));
        } finally {
          if (idaMemPtr.value != ffi.nullptr) {
            IDAFree(idaMemPtr);
          }
          if (ls != ffi.nullptr) {
            SUNLinSolFree(ls);
          }
          if (a != ffi.nullptr) {
            SUNMatDestroy(a);
          }
          if (yp != ffi.nullptr) {
            N_VDestroy(yp);
          }
          if (yy != ffi.nullptr) {
            N_VDestroy(yy);
          }
          resCallable.close();
          expect(SUNContext_Free(ctxPtr), equals(SUNErrCode_.SUN_SUCCESS));
        }
      });
    });

    test('KINSOL solves x^2 - 4 = 0 via KINCreate, KINInit, and KINSol', () {
      using((arena) {
        final ctxPtr = arena<SUNContext>();
        expect(
          SUNContext_Create(SUN_COMM_NULL, ctxPtr),
          equals(SUNErrCode_.SUN_SUCCESS),
        );
        final ctx = ctxPtr.value;

        int sysCallback(
          N_Vector uu,
          N_Vector fval,
          ffi.Pointer<ffi.Void> userData,
        ) {
          final uData = N_VGetArrayPointer(uu);
          final fData = N_VGetArrayPointer(fval);
          final x = uData[0];
          fData[0] = x * x - 4.0;
          return 0;
        }

        final sysCallable =
            ffi.NativeCallable<
              ffi.Int Function(N_Vector, N_Vector, ffi.Pointer<ffi.Void>)
            >.isolateLocal(sysCallback, exceptionalReturn: -1);

        N_Vector u = ffi.nullptr;
        N_Vector uScale = ffi.nullptr;
        N_Vector fScale = ffi.nullptr;
        SUNMatrix a = ffi.nullptr;
        SUNLinearSolver ls = ffi.nullptr;
        final kinMemPtr = arena<ffi.Pointer<ffi.Void>>();
        kinMemPtr.value = ffi.nullptr;

        try {
          u = N_VNew_Serial(1, ctx);
          uScale = N_VNew_Serial(1, ctx);
          fScale = N_VNew_Serial(1, ctx);
          expect(u, isNot(equals(ffi.nullptr)));
          expect(uScale, isNot(equals(ffi.nullptr)));
          expect(fScale, isNot(equals(ffi.nullptr)));

          N_VGetArrayPointer(u)[0] = 3.0;
          N_VConst(1.0, uScale);
          N_VConst(1.0, fScale);

          final mem = KINCreate(ctx);
          expect(mem, isNot(equals(ffi.nullptr)));
          kinMemPtr.value = mem;

          expect(
            KINInit(mem, sysCallable.nativeFunction, u),
            equals(KIN_SUCCESS),
          );
          expect(KINSetFuncNormTol(mem, 1e-12), equals(KIN_SUCCESS));

          a = SUNDenseMatrix(1, 1, ctx);
          expect(a, isNot(equals(ffi.nullptr)));
          ls = SUNLinSol_Dense(u, a, ctx);
          expect(ls, isNot(equals(ffi.nullptr)));
          expect(KINSetLinearSolver(mem, ls, a), equals(KIN_SUCCESS));

          final flag = KINSol(mem, u, KIN_LINESEARCH, uScale, fScale);
          expect(
            flag,
            anyOf(equals(KIN_SUCCESS), equals(KIN_INITIAL_GUESS_OK)),
          );
          expect(N_VGetArrayPointer(u)[0], closeTo(2.0, 1e-10));
        } finally {
          if (kinMemPtr.value != ffi.nullptr) {
            KINFree(kinMemPtr);
          }
          if (ls != ffi.nullptr) {
            SUNLinSolFree(ls);
          }
          if (a != ffi.nullptr) {
            SUNMatDestroy(a);
          }
          if (fScale != ffi.nullptr) {
            N_VDestroy(fScale);
          }
          if (uScale != ffi.nullptr) {
            N_VDestroy(uScale);
          }
          if (u != ffi.nullptr) {
            N_VDestroy(u);
          }
          sysCallable.close();
          expect(SUNContext_Free(ctxPtr), equals(SUNErrCode_.SUN_SUCCESS));
        }
      });
    });
  });
}
