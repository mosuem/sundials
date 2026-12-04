// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:ffi' as ffi;

import 'package:meta/meta.dart';

import 'bindings/sundials_bindings.g.dart' as raw;
import 'context.dart';
import 'exceptions.dart';

/// Preconditioning mode for iterative Krylov linear solvers.
enum PreconditionerType {
  /// No preconditioning (`SUN_PREC_NONE`).
  none,

  /// Left preconditioning (`SUN_PREC_LEFT`).
  left,

  /// Right preconditioning (`SUN_PREC_RIGHT`).
  right,

  /// Both left and right preconditioning (`SUN_PREC_BOTH`).
  both,
}

/// Gram-Schmidt orthogonalization variant for GMRES-family Krylov solvers.
enum GramSchmidtType {
  /// Modified Gram-Schmidt orthogonalization (`SUN_MODIFIED_GS`).
  modified,

  /// Classical Gram-Schmidt orthogonalization (`SUN_CLASSICAL_GS`).
  classical,
}

/// Configuration selecting the `SUNLinearSolver` (and optional `SUNMatrix`)
/// used by SUNDIALS implicit time integrators and nonlinear solvers.
@immutable
sealed class LinearSolverConfig {
  /// Base constructor for linear solver configurations.
  const LinearSolverConfig();
}

/// Direct dense LU linear solver (`SUNLinSol_Dense` + `SUNDenseMatrix`).
@immutable
final class DenseLinearSolver extends LinearSolverConfig {
  /// Configures a direct dense linear solver.
  const DenseLinearSolver();
}

/// Direct banded LU linear solver (`SUNLinSol_Band` + `SUNBandMatrix`).
@immutable
final class BandLinearSolver extends LinearSolverConfig {
  /// Configures a direct banded linear solver with [upperBandwidth]
  /// superdiagonals and [lowerBandwidth] subdiagonals.
  const BandLinearSolver({
    required this.upperBandwidth,
    required this.lowerBandwidth,
  });

  /// Number of superdiagonals (`mu`).
  final int upperBandwidth;

  /// Number of subdiagonals (`ml`).
  final int lowerBandwidth;
}

/// Matrix-free Scaled Preconditioned GMRES linear solver (`SUNLinSol_SPGMR`).
@immutable
final class SpgmrLinearSolver extends LinearSolverConfig {
  /// Configures an SPGMR Krylov linear solver.
  ///
  /// Setting [maxKrylovDim] to `0` uses the SUNDIALS default (`5`).
  const SpgmrLinearSolver({
    this.maxKrylovDim = 0,
    this.pretype = PreconditionerType.none,
    this.gsType = GramSchmidtType.modified,
  });

  /// Maximum Krylov subspace dimension (`maxl`, `0` for SUNDIALS default).
  final int maxKrylovDim;

  /// Preconditioning mode.
  final PreconditionerType pretype;

  /// Gram-Schmidt orthogonalization algorithm.
  final GramSchmidtType gsType;
}

/// Matrix-free Scaled Preconditioned Flexible GMRES linear solver
/// (`SUNLinSol_SPFGMR`).
@immutable
final class SpfgmrLinearSolver extends LinearSolverConfig {
  /// Configures an SPFGMR Krylov linear solver.
  ///
  /// Setting [maxKrylovDim] to `0` uses the SUNDIALS default (`5`).
  const SpfgmrLinearSolver({
    this.maxKrylovDim = 0,
    this.pretype = PreconditionerType.none,
    this.gsType = GramSchmidtType.modified,
  });

  /// Maximum Krylov subspace dimension (`maxl`, `0` for SUNDIALS default).
  final int maxKrylovDim;

  /// Preconditioning mode.
  final PreconditionerType pretype;

  /// Gram-Schmidt orthogonalization algorithm.
  final GramSchmidtType gsType;
}

/// Matrix-free Scaled Preconditioned Bi-CGStab linear solver
/// (`SUNLinSol_SPBCGS`).
@immutable
final class SpbcgsLinearSolver extends LinearSolverConfig {
  /// Configures an SPBCGS Krylov linear solver.
  ///
  /// Setting [maxKrylovDim] to `0` uses the SUNDIALS default (`5`).
  const SpbcgsLinearSolver({
    this.maxKrylovDim = 0,
    this.pretype = PreconditionerType.none,
  });

  /// Maximum Krylov subspace dimension (`maxl`, `0` for SUNDIALS default).
  final int maxKrylovDim;

  /// Preconditioning mode.
  final PreconditionerType pretype;
}

/// Matrix-free Scaled Preconditioned Transpose-Free QMR linear solver
/// (`SUNLinSol_SPTFQMR`).
@immutable
final class SptfqmrLinearSolver extends LinearSolverConfig {
  /// Configures an SPTFQMR Krylov linear solver.
  ///
  /// Setting [maxKrylovDim] to `0` uses the SUNDIALS default (`5`).
  const SptfqmrLinearSolver({
    this.maxKrylovDim = 0,
    this.pretype = PreconditionerType.none,
  });

  /// Maximum Krylov subspace dimension (`maxl`, `0` for SUNDIALS default).
  final int maxKrylovDim;

  /// Preconditioning mode.
  final PreconditionerType pretype;
}

/// Allocates the native `(SUNMatrix, SUNLinearSolver)` pair corresponding to
/// [config] for a system of dimension [size].
///
/// For matrix-free Krylov solvers, `matrix` is `ffi.nullptr`.
@internal
({raw.SUNMatrix matrix, raw.SUNLinearSolver solver}) createNativeLinearSolver({
  required LinearSolverConfig config,
  required int size,
  required raw.N_Vector template,
  required SundialsContext context,
}) {
  final ctx = context.pointer;
  switch (config) {
    case DenseLinearSolver():
      final mat = raw.SUNDenseMatrix(size, size, ctx);
      keepAlive(context);
      if (mat == ffi.nullptr) {
        throw const SundialsException(
          solver: 'SUNLinearSolver',
          operation: 'SUNDenseMatrix',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to allocate dense Jacobian matrix.',
        );
      }
      final ls = raw.SUNLinSol_Dense(template, mat, ctx);
      keepAlive(context);
      if (ls == ffi.nullptr) {
        raw.SUNMatDestroy(mat);
        throw const SundialsException(
          solver: 'SUNLinearSolver',
          operation: 'SUNLinSol_Dense',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to create SUNLinSol_Dense linear solver.',
        );
      }
      return (matrix: mat, solver: ls);

    case BandLinearSolver(:final upperBandwidth, :final lowerBandwidth):
      if (upperBandwidth < 0 || upperBandwidth >= size) {
        throw ArgumentError.value(
          upperBandwidth,
          'upperBandwidth',
          'Must be in range [0, ${size - 1}].',
        );
      }
      if (lowerBandwidth < 0 || lowerBandwidth >= size) {
        throw ArgumentError.value(
          lowerBandwidth,
          'lowerBandwidth',
          'Must be in range [0, ${size - 1}].',
        );
      }
      final mat = raw.SUNBandMatrix(size, upperBandwidth, lowerBandwidth, ctx);
      keepAlive(context);
      if (mat == ffi.nullptr) {
        throw const SundialsException(
          solver: 'SUNLinearSolver',
          operation: 'SUNBandMatrix',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to allocate banded Jacobian matrix.',
        );
      }
      final ls = raw.SUNLinSol_Band(template, mat, ctx);
      keepAlive(context);
      if (ls == ffi.nullptr) {
        raw.SUNMatDestroy(mat);
        throw const SundialsException(
          solver: 'SUNLinearSolver',
          operation: 'SUNLinSol_Band',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to create SUNLinSol_Band linear solver.',
        );
      }
      return (matrix: mat, solver: ls);

    case SpgmrLinearSolver(:final maxKrylovDim, :final pretype, :final gsType):
      _validateMaxKrylovDim(maxKrylovDim);
      final ls = raw.SUNLinSol_SPGMR(
        template,
        _precTypeCode(pretype),
        maxKrylovDim,
        ctx,
      );
      keepAlive(context);
      if (ls == ffi.nullptr) {
        throw const SundialsException(
          solver: 'SUNLinearSolver',
          operation: 'SUNLinSol_SPGMR',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to create SUNLinSol_SPGMR linear solver.',
        );
      }
      final gsRc = raw.SUNLinSol_SPGMRSetGSType(ls, _gsTypeCode(gsType));
      if (gsRc != raw.SUNErrCode_.SUN_SUCCESS) {
        raw.SUNLinSolFree(ls);
        checkSundialsCode(
          gsRc,
          solver: 'SUNLinearSolver',
          operation: 'SUNLinSol_SPGMRSetGSType',
          detail: context.lastErrorMessage,
        );
      }
      return (matrix: ffi.nullptr, solver: ls);

    case SpfgmrLinearSolver(:final maxKrylovDim, :final pretype, :final gsType):
      _validateMaxKrylovDim(maxKrylovDim);
      final ls = raw.SUNLinSol_SPFGMR(
        template,
        _precTypeCode(pretype),
        maxKrylovDim,
        ctx,
      );
      keepAlive(context);
      if (ls == ffi.nullptr) {
        throw const SundialsException(
          solver: 'SUNLinearSolver',
          operation: 'SUNLinSol_SPFGMR',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to create SUNLinSol_SPFGMR linear solver.',
        );
      }
      final gsRc = raw.SUNLinSol_SPFGMRSetGSType(ls, _gsTypeCode(gsType));
      if (gsRc != raw.SUNErrCode_.SUN_SUCCESS) {
        raw.SUNLinSolFree(ls);
        checkSundialsCode(
          gsRc,
          solver: 'SUNLinearSolver',
          operation: 'SUNLinSol_SPFGMRSetGSType',
          detail: context.lastErrorMessage,
        );
      }
      return (matrix: ffi.nullptr, solver: ls);

    case SpbcgsLinearSolver(:final maxKrylovDim, :final pretype):
      _validateMaxKrylovDim(maxKrylovDim);
      final ls = raw.SUNLinSol_SPBCGS(
        template,
        _precTypeCode(pretype),
        maxKrylovDim,
        ctx,
      );
      keepAlive(context);
      if (ls == ffi.nullptr) {
        throw const SundialsException(
          solver: 'SUNLinearSolver',
          operation: 'SUNLinSol_SPBCGS',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to create SUNLinSol_SPBCGS linear solver.',
        );
      }
      return (matrix: ffi.nullptr, solver: ls);

    case SptfqmrLinearSolver(:final maxKrylovDim, :final pretype):
      _validateMaxKrylovDim(maxKrylovDim);
      final ls = raw.SUNLinSol_SPTFQMR(
        template,
        _precTypeCode(pretype),
        maxKrylovDim,
        ctx,
      );
      keepAlive(context);
      if (ls == ffi.nullptr) {
        throw const SundialsException(
          solver: 'SUNLinearSolver',
          operation: 'SUNLinSol_SPTFQMR',
          code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
          message: 'Failed to create SUNLinSol_SPTFQMR linear solver.',
        );
      }
      return (matrix: ffi.nullptr, solver: ls);
  }
}

void _validateMaxKrylovDim(int maxKrylovDim) {
  if (maxKrylovDim < 0) {
    throw ArgumentError.value(
      maxKrylovDim,
      'maxKrylovDim',
      'Must be non-negative (0 uses SUNDIALS default).',
    );
  }
}

int _precTypeCode(PreconditionerType pretype) => switch (pretype) {
  PreconditionerType.none => raw.SUNPrecType.SUN_PREC_NONE,
  PreconditionerType.left => raw.SUNPrecType.SUN_PREC_LEFT,
  PreconditionerType.right => raw.SUNPrecType.SUN_PREC_RIGHT,
  PreconditionerType.both => raw.SUNPrecType.SUN_PREC_BOTH,
};

int _gsTypeCode(GramSchmidtType gsType) => switch (gsType) {
  GramSchmidtType.modified => raw.SUNGramSchmidtType.SUN_MODIFIED_GS,
  GramSchmidtType.classical => raw.SUNGramSchmidtType.SUN_CLASSICAL_GS,
};
