// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

import 'bindings/sundials_bindings.g.dart' as raw;

/// Exception thrown when a native SUNDIALS routine returns an error status.
@immutable
final class SundialsException implements Exception {
  /// Creates a [SundialsException] describing a native SUNDIALS failure.
  const SundialsException({
    required this.solver,
    required this.operation,
    required this.code,
    required this.message,
    this.detail,
  });

  /// Name of the SUNDIALS module or solver (e.g. `'CVODE'`, `'ARKODE'`,
  /// `'IDA'`, `'KINSOL'`, or `'SUNDIALS'`).
  final String solver;

  /// Name of the native SUNDIALS function that failed.
  final String operation;

  /// Native integer return code produced by SUNDIALS.
  final int code;

  /// Human-readable error flag or status description for [code].
  final String message;

  /// Optional extra diagnostic detail captured from the SUNDIALS error handler.
  final String? detail;

  @override
  String toString() {
    final base = 'SundialsException($solver.$operation, code $code): $message';
    final extra = detail;
    if (extra == null || extra.isEmpty) {
      return base;
    }
    return '$base ($extra)';
  }
}

/// Checks a SUNDIALS return [code] and throws [SundialsException] if non-zero.
void checkSundialsCode(
  int code, {
  required String solver,
  required String operation,
  String? detail,
}) {
  if (code == 0) {
    return;
  }
  throw SundialsException(
    solver: solver,
    operation: operation,
    code: code,
    message: _describeReturnCode(solver, code),
    detail: detail,
  );
}

/// Returns the version string of the linked native SUNDIALS library.
String sundialsVersion() => using((arena) {
  const bufferLen = 64;
  final buf = arena<ffi.Char>(bufferLen);
  final rc = raw.SUNDIALSGetVersion(buf, bufferLen);
  checkSundialsCode(rc, solver: 'SUNDIALS', operation: 'SUNDIALSGetVersion');
  return buf.cast<Utf8>().toDartString();
});

String _describeReturnCode(String solver, int code) => switch (solver) {
  'CVODE' ||
  'CVODES' => _readAndFreeFlagName(raw.CVodeGetReturnFlagName(code), code),
  'ARKODE' => _readAndFreeFlagName(raw.ARKodeGetReturnFlagName(code), code),
  'IDA' || 'IDAS' => _readAndFreeFlagName(raw.IDAGetReturnFlagName(code), code),
  'KINSOL' => _readAndFreeFlagName(raw.KINGetReturnFlagName(code), code),
  _ => _describeCoreErrCode(code),
};

String _readAndFreeFlagName(ffi.Pointer<ffi.Char> ptr, int code) {
  if (ptr == ffi.nullptr) {
    return 'Error code $code';
  }
  try {
    return ptr.cast<Utf8>().toDartString();
  } finally {
    malloc.free(ptr);
  }
}

String _describeCoreErrCode(int code) => switch (code) {
  raw.SUNErrCode_.SUN_SUCCESS => 'SUN_SUCCESS',
  raw.SUNErrCode_.SUN_ERR_ARG_CORRUPT => 'SUN_ERR_ARG_CORRUPT',
  raw.SUNErrCode_.SUN_ERR_ARG_INCOMPATIBLE => 'SUN_ERR_ARG_INCOMPATIBLE',
  raw.SUNErrCode_.SUN_ERR_ARG_OUTOFRANGE => 'SUN_ERR_ARG_OUTOFRANGE',
  raw.SUNErrCode_.SUN_ERR_ARG_WRONGTYPE => 'SUN_ERR_ARG_WRONGTYPE',
  raw.SUNErrCode_.SUN_ERR_ARG_DIMSMISMATCH => 'SUN_ERR_ARG_DIMSMISMATCH',
  raw.SUNErrCode_.SUN_ERR_GENERIC => 'SUN_ERR_GENERIC',
  raw.SUNErrCode_.SUN_ERR_CORRUPT => 'SUN_ERR_CORRUPT',
  raw.SUNErrCode_.SUN_ERR_OUTOFRANGE => 'SUN_ERR_OUTOFRANGE',
  raw.SUNErrCode_.SUN_ERR_FILE_OPEN => 'SUN_ERR_FILE_OPEN',
  raw.SUNErrCode_.SUN_ERR_OP_FAIL => 'SUN_ERR_OP_FAIL',
  raw.SUNErrCode_.SUN_ERR_MEM_FAIL => 'SUN_ERR_MEM_FAIL',
  raw.SUNErrCode_.SUN_ERR_MALLOC_FAIL => 'SUN_ERR_MALLOC_FAIL',
  raw.SUNErrCode_.SUN_ERR_EXT_FAIL => 'SUN_ERR_EXT_FAIL',
  raw.SUNErrCode_.SUN_ERR_DESTROY_FAIL => 'SUN_ERR_DESTROY_FAIL',
  raw.SUNErrCode_.SUN_ERR_NOT_IMPLEMENTED => 'SUN_ERR_NOT_IMPLEMENTED',
  raw.SUNErrCode_.SUN_ERR_USER_FCN_FAIL => 'SUN_ERR_USER_FCN_FAIL',
  raw.SUNErrCode_.SUN_ERR_SUNCTX_CORRUPT => 'SUN_ERR_SUNCTX_CORRUPT',
  raw.SUNErrCode_.SUN_ERR_MPI_FAIL => 'SUN_ERR_MPI_FAIL',
  raw.SUNErrCode_.SUN_ERR_UNREACHABLE => 'SUN_ERR_UNREACHABLE',
  raw.SUNErrCode_.SUN_ERR_UNKNOWN => 'SUN_ERR_UNKNOWN',
  _ => 'SUNDIALS error code $code',
};
