// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'bindings/sundials_bindings.g.dart' as raw;
import 'context.dart';
import 'exceptions.dart';

/// Non-owning view over a column-major dense `SUNMatrix` passed into an
/// analytical Jacobian callback.
///
/// The lifetime of the underlying matrix is managed by SUNDIALS; do not retain
/// this view beyond the duration of the callback.
final class DenseJacobianView {
  /// Wraps an existing dense [raw.SUNMatrix] pointer without taking ownership.
  DenseJacobianView.fromPointer(this._matrix)
    : rows = raw.SUNDenseMatrix_Rows(_matrix),
      cols = raw.SUNDenseMatrix_Columns(_matrix);

  final raw.SUNMatrix _matrix;

  /// Number of matrix rows.
  final int rows;

  /// Number of matrix columns.
  final int cols;

  /// Returns entry `(row, col)` of the dense matrix.
  ///
  /// Throws [RangeError] if [row] or [col] is out of bounds.
  double get(int row, int col) {
    _checkBounds(row, col, rows, cols);
    return raw.SUNDenseMatrix_Data(_matrix)[col * rows + row];
  }

  /// Sets entry `(row, col)` of the dense matrix to [value].
  ///
  /// Throws [RangeError] if [row] or [col] is out of bounds.
  void set(int row, int col, double value) {
    _checkBounds(row, col, rows, cols);
    raw.SUNDenseMatrix_Data(_matrix)[col * rows + row] = value;
  }

  /// Returns a zero-copy live column-major [Float64List] view over the matrix
  /// storage (`entry(row, col) == data[col * rows + row]`).
  Float64List asTypedList() =>
      raw.SUNDenseMatrix_Data(_matrix).asTypedList(rows * cols);

  /// Sets all entries of this matrix to zero.
  void zero() {
    final rc = raw.SUNMatZero(_matrix);
    checkSundialsCode(rc, solver: 'SUNMatrix', operation: 'SUNMatZero');
  }
}

/// Owning wrapper for a column-major dense `SUNMatrix` (`SUNDenseMatrix`) with
/// automatic [ffi.NativeFinalizer] cleanup (`SUNMatDestroy`) and explicit
/// idempotent [dispose].
final class SundialsDenseMatrix implements ffi.Finalizable {
  /// Allocates a zero-initialized [rows] x [cols] dense `SUNMatrix`.
  ///
  /// Throws [ArgumentError] if [rows] or [cols] is not positive.
  factory SundialsDenseMatrix(
    int rows,
    int cols, {
    required SundialsContext context,
  }) {
    if (rows <= 0) {
      throw ArgumentError.value(rows, 'rows', 'Must be positive.');
    }
    if (cols <= 0) {
      throw ArgumentError.value(cols, 'cols', 'Must be positive.');
    }
    final mat = raw.SUNDenseMatrix(rows, cols, context.pointer);
    keepAlive(context);
    if (mat == ffi.nullptr) {
      throw const SundialsException(
        solver: 'SUNMatrix',
        operation: 'SUNDenseMatrix',
        code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
        message: 'Failed to allocate SUNDenseMatrix.',
      );
    }
    raw.SUNMatZero(mat);
    return SundialsDenseMatrix._(mat, rows, cols, context);
  }

  SundialsDenseMatrix._(this._matrix, this.rows, this.cols, this._context) {
    _finalizer.attach(
      this,
      _matrix.cast<ffi.Void>(),
      detach: this,
      externalSize: rows * cols * ffi.sizeOf<ffi.Double>(),
    );
  }

  static final ffi.NativeFinalizer _finalizer = ffi.NativeFinalizer(
    // Recorded, unlike `Native.addressOf`, so the link hook keeps it.
    raw.sundialsAddresses.SUNMatDestroy.cast<ffi.NativeFinalizerFunction>(),
  );

  // Kept alive so the underlying SUNContext outlives this SUNMatrix.
  // ignore: unused_field
  final SundialsContext _context;
  final raw.SUNMatrix _matrix;
  bool _disposed = false;

  /// Number of matrix rows.
  final int rows;

  /// Number of matrix columns.
  final int cols;

  /// Whether [dispose] has been called on this matrix.
  bool get isDisposed => _disposed;

  /// Underlying native `SUNMatrix` pointer.
  ///
  /// Throws [StateError] after [dispose].
  raw.SUNMatrix get pointer {
    _ensureNotDisposed();
    return _matrix;
  }

  /// Reads entry `(row, col)` from column-major storage.
  ///
  /// Throws [StateError] after [dispose] or [RangeError] if out of bounds.
  double get(int row, int col) {
    _ensureNotDisposed();
    _checkBounds(row, col, rows, cols);
    final value = raw.SUNDenseMatrix_Data(_matrix)[col * rows + row];
    keepAlive(this);
    return value;
  }

  /// Writes [value] to entry `(row, col)` in column-major storage.
  ///
  /// Throws [StateError] after [dispose] or [RangeError] if out of bounds.
  void set(int row, int col, double value) {
    _ensureNotDisposed();
    _checkBounds(row, col, rows, cols);
    raw.SUNDenseMatrix_Data(_matrix)[col * rows + row] = value;
    keepAlive(this);
  }

  /// Returns a zero-copy live column-major [Float64List] view over the matrix
  /// storage (`entry(row, col) == data[col * rows + row]`).
  ///
  /// Throws [StateError] after [dispose].
  Float64List asTypedList() {
    _ensureNotDisposed();
    final data = raw.SUNDenseMatrix_Data(_matrix);
    keepAlive(this);
    return data.asTypedList(rows * cols);
  }

  /// Sets all entries of this matrix to zero.
  ///
  /// Throws [StateError] after [dispose].
  void zero() {
    _ensureNotDisposed();
    final rc = raw.SUNMatZero(_matrix);
    keepAlive(this);
    checkSundialsCode(rc, solver: 'SUNMatrix', operation: 'SUNMatZero');
  }

  /// Destroys the underlying `SUNMatrix` immediately.
  ///
  /// Safe to call multiple times (idempotent).
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _finalizer.detach(this);
    raw.SUNMatDestroy(_matrix);
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw StateError('SundialsDenseMatrix has already been disposed.');
    }
  }
}

/// Non-owning view over a banded `SUNMatrix` passed into an analytical
/// Jacobian callback.
///
/// Uses SUNDIALS' banded storage layout (`SM_ELEMENT_B(A, i, j) =
/// cols[j][i - j + s_mu]`). Do not retain this view beyond the callback.
final class BandJacobianView {
  /// Wraps an existing banded [raw.SUNMatrix] pointer without taking ownership.
  BandJacobianView.fromPointer(this._matrix)
    : size = raw.SUNBandMatrix_Rows(_matrix),
      upperBandwidth = raw.SUNBandMatrix_UpperBandwidth(_matrix),
      lowerBandwidth = raw.SUNBandMatrix_LowerBandwidth(_matrix),
      _storedUpperBandwidth = raw.SUNBandMatrix_StoredUpperBandwidth(_matrix);

  final raw.SUNMatrix _matrix;
  final int _storedUpperBandwidth;

  /// Matrix dimension `N` (the matrix is `N x N`).
  final int size;

  /// Number of rows (`N`).
  int get rows => size;

  /// Number of columns (`N`).
  int get cols => size;

  /// Upper half-bandwidth `mu` (number of superdiagonals).
  final int upperBandwidth;

  /// Lower half-bandwidth `ml` (number of subdiagonals).
  final int lowerBandwidth;

  /// Returns entry `(row, col)` of the banded matrix, or `0.0` if `(row, col)`
  /// lies outside the declared band.
  ///
  /// Throws [RangeError] if [row] or [col] is out of bounds.
  double get(int row, int col) {
    _checkBounds(row, col, size, size);
    if (row - col > lowerBandwidth || col - row > upperBandwidth) {
      return 0.0;
    }
    return raw.SUNBandMatrix_Cols(_matrix)[col][row -
        col +
        _storedUpperBandwidth];
  }

  /// Sets entry `(row, col)` within the matrix band to [value].
  ///
  /// Throws [RangeError] if [row] or [col] is out of bounds, or [ArgumentError]
  /// if `(row, col)` lies outside `[-upperBandwidth, +lowerBandwidth]`.
  void set(int row, int col, double value) {
    _checkBounds(row, col, size, size);
    _checkBand(row, col, upperBandwidth, lowerBandwidth);
    raw.SUNBandMatrix_Cols(_matrix)[col][row - col + _storedUpperBandwidth] =
        value;
  }

  /// Sets all entries of this matrix to zero.
  void zero() {
    final rc = raw.SUNMatZero(_matrix);
    checkSundialsCode(rc, solver: 'SUNMatrix', operation: 'SUNMatZero');
  }
}

/// Owning wrapper for a banded `SUNMatrix` (`SUNBandMatrix`) with automatic
/// [ffi.NativeFinalizer] cleanup (`SUNMatDestroy`) and explicit idempotent
/// [dispose].
final class SundialsBandMatrix implements ffi.Finalizable {
  /// Allocates a zero-initialized [size] x [size] banded `SUNMatrix` with
  /// [upperBandwidth] superdiagonals and [lowerBandwidth] subdiagonals.
  ///
  /// Throws [ArgumentError] if [size] is not positive or bandwidths are out of
  /// range (`0 <= bandwidth < size`).
  factory SundialsBandMatrix(
    int size, {
    required int upperBandwidth,
    required int lowerBandwidth,
    required SundialsContext context,
  }) {
    if (size <= 0) {
      throw ArgumentError.value(size, 'size', 'Must be positive.');
    }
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
    final mat = raw.SUNBandMatrix(
      size,
      upperBandwidth,
      lowerBandwidth,
      context.pointer,
    );
    keepAlive(context);
    if (mat == ffi.nullptr) {
      throw const SundialsException(
        solver: 'SUNMatrix',
        operation: 'SUNBandMatrix',
        code: raw.SUNErrCode_.SUN_ERR_MEM_FAIL,
        message: 'Failed to allocate SUNBandMatrix.',
      );
    }
    raw.SUNMatZero(mat);
    final smu = raw.SUNBandMatrix_StoredUpperBandwidth(mat);
    final ldata = raw.SUNBandMatrix_LData(mat);
    return SundialsBandMatrix._(
      mat,
      size: size,
      upperBandwidth: upperBandwidth,
      lowerBandwidth: lowerBandwidth,
      storedUpperBandwidth: smu,
      ldata: ldata,
      context: context,
    );
  }

  SundialsBandMatrix._(
    this._matrix, {
    required this.size,
    required this.upperBandwidth,
    required this.lowerBandwidth,
    required int storedUpperBandwidth,
    required int ldata,
    required SundialsContext context,
  }) : _storedUpperBandwidth = storedUpperBandwidth,
       _context = context {
    _finalizer.attach(
      this,
      _matrix.cast<ffi.Void>(),
      detach: this,
      externalSize: ldata * ffi.sizeOf<ffi.Double>(),
    );
  }

  static final ffi.NativeFinalizer _finalizer = ffi.NativeFinalizer(
    // Recorded, unlike `Native.addressOf`, so the link hook keeps it.
    raw.sundialsAddresses.SUNMatDestroy.cast<ffi.NativeFinalizerFunction>(),
  );

  // Kept alive so the underlying SUNContext outlives this SUNMatrix.
  // ignore: unused_field
  final SundialsContext _context;
  final raw.SUNMatrix _matrix;
  final int _storedUpperBandwidth;
  bool _disposed = false;

  /// Matrix dimension `N` (the matrix is `N x N`).
  final int size;

  /// Number of rows (`N`).
  int get rows => size;

  /// Number of columns (`N`).
  int get cols => size;

  /// Upper half-bandwidth `mu` (number of superdiagonals).
  final int upperBandwidth;

  /// Lower half-bandwidth `ml` (number of subdiagonals).
  final int lowerBandwidth;

  /// Whether [dispose] has been called on this matrix.
  bool get isDisposed => _disposed;

  /// Underlying native `SUNMatrix` pointer.
  ///
  /// Throws [StateError] after [dispose].
  raw.SUNMatrix get pointer {
    _ensureNotDisposed();
    return _matrix;
  }

  /// Reads entry `(row, col)` from banded storage, returning `0.0` outside the
  /// declared band.
  ///
  /// Throws [StateError] after [dispose] or [RangeError] if out of bounds.
  double get(int row, int col) {
    _ensureNotDisposed();
    _checkBounds(row, col, size, size);
    if (row - col > lowerBandwidth || col - row > upperBandwidth) {
      return 0.0;
    }
    final value = raw.SUNBandMatrix_Cols(
      _matrix,
    )[col][row - col + _storedUpperBandwidth];
    keepAlive(this);
    return value;
  }

  /// Writes [value] to entry `(row, col)` within the declared band.
  ///
  /// Throws [StateError] after [dispose], [RangeError] if out of bounds, or
  /// [ArgumentError] if `(row, col)` lies outside the band.
  void set(int row, int col, double value) {
    _ensureNotDisposed();
    _checkBounds(row, col, size, size);
    _checkBand(row, col, upperBandwidth, lowerBandwidth);
    raw.SUNBandMatrix_Cols(_matrix)[col][row - col + _storedUpperBandwidth] =
        value;
    keepAlive(this);
  }

  /// Sets all entries of this matrix to zero.
  ///
  /// Throws [StateError] after [dispose].
  void zero() {
    _ensureNotDisposed();
    final rc = raw.SUNMatZero(_matrix);
    keepAlive(this);
    checkSundialsCode(rc, solver: 'SUNMatrix', operation: 'SUNMatZero');
  }

  /// Destroys the underlying `SUNMatrix` immediately.
  ///
  /// Safe to call multiple times (idempotent).
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _finalizer.detach(this);
    raw.SUNMatDestroy(_matrix);
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw StateError('SundialsBandMatrix has already been disposed.');
    }
  }
}

void _checkBounds(int row, int col, int rows, int cols) {
  if (row < 0 || row >= rows) {
    throw RangeError.range(row, 0, rows - 1, 'row');
  }
  if (col < 0 || col >= cols) {
    throw RangeError.range(col, 0, cols - 1, 'col');
  }
}

void _checkBand(int row, int col, int upperBandwidth, int lowerBandwidth) {
  if (row - col > lowerBandwidth || col - row > upperBandwidth) {
    throw ArgumentError(
      'Entry ($row, $col) is outside band '
      '(upperBandwidth=$upperBandwidth, lowerBandwidth=$lowerBandwidth).',
    );
  }
}
