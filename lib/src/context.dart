// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

import 'bindings/sundials_bindings.g.dart' as raw;
import 'exceptions.dart';

/// Prevents the garbage collector from finalizing [object] before a native
/// FFI call that borrows its underlying pointer returns.
@internal
@pragma('vm:never-inline')
void keepAlive(Object? object) {
  if (identical(object, const Object())) {
    throw StateError('Unreachable');
  }
}

final class _ContextResources {
  _ContextResources(this.contextPtrCell);

  final ffi.Pointer<raw.SUNContext> contextPtrCell;
  ffi.NativeCallable<raw.SUNErrHandlerFnFunction>? errHandlerCallable;
  String? lastErrorMessage;
  bool disposed = false;

  void dispose() {
    if (disposed) {
      return;
    }
    disposed = true;
    if (contextPtrCell.value != ffi.nullptr) {
      raw.SUNContext_Free(contextPtrCell);
    }
    calloc.free(contextPtrCell);
    errHandlerCallable?.close();
    errHandlerCallable = null;
  }
}

/// Owns a native `SUNContext` shared by SUNDIALS vectors, matrices, linear
/// solvers, and time/nonlinear integrators.
///
/// Installs a per-context error handler that captures the most recent native
/// error message in [lastErrorMessage] and clears SUNDIALS' default stderr
/// handler so errors are surfaced cleanly through [SundialsException].
///
/// Backed by automatic [Finalizer] cleanup as well as explicit idempotent
/// [dispose].
final class SundialsContext implements ffi.Finalizable {
  /// Allocates a new native `SUNContext`.
  factory SundialsContext() {
    final ptrCell = calloc<raw.SUNContext>();
    final createRc = raw.SUNContext_Create(raw.SUN_COMM_NULL, ptrCell);
    if (createRc != raw.SUNErrCode_.SUN_SUCCESS ||
        ptrCell.value == ffi.nullptr) {
      calloc.free(ptrCell);
      checkSundialsCode(
        createRc == 0 ? raw.SUNErrCode_.SUN_ERR_MEM_FAIL : createRc,
        solver: 'SUNContext',
        operation: 'SUNContext_Create',
      );
    }

    final resources = _ContextResources(ptrCell);
    try {
      final ctx = ptrCell.value;
      final clearRc = raw.SUNContext_ClearErrHandlers(ctx);
      checkSundialsCode(
        clearRc,
        solver: 'SUNContext',
        operation: 'SUNContext_ClearErrHandlers',
      );

      final errCallable =
          ffi.NativeCallable<raw.SUNErrHandlerFnFunction>.isolateLocal((
            int line,
            ffi.Pointer<ffi.Char> func,
            ffi.Pointer<ffi.Char> file,
            ffi.Pointer<ffi.Char> msg,
            int errCode,
            ffi.Pointer<ffi.Void> errUserData,
            raw.SUNContext sunctx,
          ) {
            final funcName = func == ffi.nullptr
                ? ''
                : func.cast<Utf8>().toDartString();
            final message = msg == ffi.nullptr
                ? ''
                : msg.cast<Utf8>().toDartString();
            if (funcName.isNotEmpty && message.isNotEmpty) {
              resources.lastErrorMessage = '$funcName: $message';
            } else if (message.isNotEmpty) {
              resources.lastErrorMessage = message;
            } else if (funcName.isNotEmpty) {
              resources.lastErrorMessage = '$funcName (code $errCode)';
            } else {
              resources.lastErrorMessage = 'SUNDIALS error $errCode';
            }
          });
      resources.errHandlerCallable = errCallable;

      final pushRc = raw.SUNContext_PushErrHandler(
        ctx,
        errCallable.nativeFunction,
        ffi.nullptr,
      );
      checkSundialsCode(
        pushRc,
        solver: 'SUNContext',
        operation: 'SUNContext_PushErrHandler',
      );

      return SundialsContext._(resources);
    } catch (_) {
      resources.dispose();
      rethrow;
    }
  }

  SundialsContext._(this._resources) {
    _finalizer.attach(this, _resources, detach: this);
  }

  static final Finalizer<_ContextResources> _finalizer =
      Finalizer<_ContextResources>((resources) => resources.dispose());

  final _ContextResources _resources;

  /// Whether [dispose] has already been called on this context.
  bool get isDisposed => _resources.disposed;

  /// Underlying native `SUNContext` handle.
  ///
  /// Throws [StateError] after [dispose].
  raw.SUNContext get pointer {
    _ensureNotDisposed();
    return _resources.contextPtrCell.value;
  }

  /// Most recent error message reported to this context's SUNDIALS error
  /// handler, or `null` if no error has been recorded since creation or the
  /// last [clearLastError] call.
  ///
  /// Throws [StateError] after [dispose].
  String? get lastErrorMessage {
    _ensureNotDisposed();
    return _resources.lastErrorMessage;
  }

  /// Clears [lastErrorMessage].
  ///
  /// Throws [StateError] after [dispose].
  void clearLastError() {
    _ensureNotDisposed();
    _resources.lastErrorMessage = null;
  }

  /// Frees the underlying `SUNContext` and closes its native error-handler
  /// callback immediately.
  ///
  /// Safe to call multiple times (idempotent).
  void dispose() {
    if (_resources.disposed) {
      return;
    }
    _finalizer.detach(this);
    _resources.dispose();
  }

  void _ensureNotDisposed() {
    if (_resources.disposed) {
      throw StateError('SundialsContext has already been disposed.');
    }
  }
}
