// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'bindings/sundials_bindings.g.dart' as raw;
import 'context.dart';
import 'exceptions.dart';

/// Serial double-precision SUNDIALS `N_Vector` with automatic
/// [ffi.NativeFinalizer] cleanup (`N_VDestroy`) and explicit idempotent
/// [dispose].
final class SundialsVector implements ffi.Finalizable {
  /// Allocates a zero-initialized serial `N_Vector` of [length] elements.
  ///
  /// Throws [ArgumentError] if [length] is not positive.
  factory SundialsVector(int length, {required SundialsContext context}) {
    if (length <= 0) {
      throw ArgumentError.value(length, 'length', 'Must be positive.');
    }
    final vec = raw.N_VNew_Serial(length, context.pointer);
    keepAlive(context);
    if (vec == ffi.nullptr) {
      throw const SundialsException(
        solver: 'SUNDIALS',
        operation: 'N_VNew_Serial',
        code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
        message: 'Failed to allocate serial N_Vector.',
      );
    }
    raw.N_VConst(0.0, vec);
    return SundialsVector._(vec, length, context);
  }

  /// Allocates a zero-initialized serial `N_Vector` of [length] elements.
  ///
  /// Throws [ArgumentError] if [length] is not positive.
  factory SundialsVector.zeros(
    int length, {
    required SundialsContext context,
  }) => SundialsVector(length, context: context);

  /// Allocates a serial `N_Vector` initialized with a copy of [values].
  ///
  /// Throws [ArgumentError] if [values] is empty.
  factory SundialsVector.fromList(
    List<double> values, {
    required SundialsContext context,
  }) {
    if (values.isEmpty) {
      throw ArgumentError.value(values.length, 'values', 'Must not be empty.');
    }
    final vector = SundialsVector(values.length, context: context);
    vector.copyFrom(values);
    return vector;
  }

  SundialsVector._(this._vector, this.length, this._context) {
    _finalizer.attach(
      this,
      _vector.cast<ffi.Void>(),
      detach: this,
      externalSize: length * ffi.sizeOf<ffi.Double>(),
    );
  }

  static final ffi.NativeFinalizer _finalizer = ffi.NativeFinalizer(
    // Recorded, unlike `Native.addressOf`, so the link hook keeps it.
    raw.sundialsAddresses.N_VDestroy.cast<ffi.NativeFinalizerFunction>(),
  );

  // Kept alive so the underlying SUNContext outlives this N_Vector.
  // ignore: unused_field
  final SundialsContext _context;
  final raw.N_Vector _vector;
  bool _disposed = false;

  /// Number of `double` elements in this vector.
  final int length;

  /// Whether [dispose] has been called on this vector.
  bool get isDisposed => _disposed;

  /// Underlying native `N_Vector` pointer.
  ///
  /// Throws [StateError] after [dispose].
  raw.N_Vector get pointer {
    _ensureNotDisposed();
    return _vector;
  }

  /// Returns a zero-copy live [Float64List] view over the native vector data.
  ///
  /// The returned view is only valid while this [SundialsVector] has not been
  /// disposed. Throws [StateError] after [dispose].
  Float64List asTypedList() {
    _ensureNotDisposed();
    final data = raw.N_VGetArrayPointer(_vector);
    keepAlive(this);
    return data.asTypedList(length);
  }

  /// Returns an independent Dart [Float64List] copy of the vector contents.
  ///
  /// Throws [StateError] after [dispose].
  Float64List toList() {
    _ensureNotDisposed();
    final copy = Float64List.fromList(
      raw.N_VGetArrayPointer(_vector).asTypedList(length),
    );
    keepAlive(this);
    return copy;
  }

  /// Copies [values] into this vector.
  ///
  /// Throws [StateError] after [dispose], or [ArgumentError] if
  /// `values.length != length`.
  void copyFrom(List<double> values) {
    _ensureNotDisposed();
    if (values.length != length) {
      throw ArgumentError.value(
        values.length,
        'values',
        'Expected length $length, got ${values.length}.',
      );
    }
    raw.N_VGetArrayPointer(_vector).asTypedList(length).setAll(0, values);
    keepAlive(this);
  }

  /// Fills every element of this vector with [value].
  ///
  /// Throws [StateError] after [dispose].
  void fill(double value) {
    _ensureNotDisposed();
    raw.N_VConst(value, _vector);
    keepAlive(this);
  }

  /// Reads the element at [index].
  ///
  /// Throws [StateError] after [dispose] or [RangeError] if out of bounds.
  double operator [](int index) {
    _ensureNotDisposed();
    RangeError.checkValidIndex(index, this, 'index', length);
    final value = raw.N_VGetArrayPointer(_vector)[index];
    keepAlive(this);
    return value;
  }

  /// Writes [value] to the element at [index].
  ///
  /// Throws [StateError] after [dispose] or [RangeError] if out of bounds.
  void operator []=(int index, double value) {
    _ensureNotDisposed();
    RangeError.checkValidIndex(index, this, 'index', length);
    raw.N_VGetArrayPointer(_vector)[index] = value;
    keepAlive(this);
  }

  /// Destroys the underlying `N_Vector` immediately.
  ///
  /// Safe to call multiple times (idempotent).
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _finalizer.detach(this);
    raw.N_VDestroy(_vector);
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw StateError('SundialsVector has already been disposed.');
    }
  }
}
