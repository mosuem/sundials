// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';

/// Computes the Euclidean (L2) norm of [values].
double l2Norm(List<double> values) {
  var sumSq = 0.0;
  for (final v in values) {
    sumSq += v * v;
  }
  return math.sqrt(sumSq);
}

/// Computes the infinity norm (maximum absolute difference) between [a] and [b].
double maxAbsDiff(List<double> a, List<double> b) {
  if (a.length != b.length) {
    throw ArgumentError('Vector lengths differ: ${a.length} vs ${b.length}.');
  }
  var maxDiff = 0.0;
  for (var i = 0; i < a.length; i++) {
    final diff = (a[i] - b[i]).abs();
    if (diff > maxDiff) {
      maxDiff = diff;
    }
  }
  return maxDiff;
}

/// Asserts that [actual] and [expected] are both finite and satisfy
/// `|actual - expected| <= atol + rtol * |expected|`.
void expectCloseScalar(
  double actual,
  double expected, {
  double rtol = 1e-6,
  double atol = 1e-9,
  String? reason,
}) {
  final prefix = reason == null ? '' : '$reason: ';
  if (!actual.isFinite) {
    fail('${prefix}actual value is not finite: $actual (expected $expected)');
  }
  if (!expected.isFinite) {
    fail('${prefix}expected value is not finite: $expected (actual $actual)');
  }
  final absErr = (actual - expected).abs();
  final threshold = atol + rtol * expected.abs();
  if (absErr > threshold) {
    final relErr = expected == 0.0 ? double.infinity : absErr / expected.abs();
    fail(
      '${prefix}scalar mismatch:\n'
      '  actual:    $actual\n'
      '  expected:  $expected\n'
      '  absErr:    $absErr (threshold: $threshold, atol=$atol, rtol=$rtol)\n'
      '  relErr:    $relErr',
    );
  }
}

/// Asserts that vectors [actual] and [expected] have equal length, finite
/// entries, and satisfy element-wise
/// `|actual[i] - expected[i]| <= atol + rtol * |expected[i]|`.
void expectCloseVector(
  List<double> actual,
  List<double> expected, {
  double rtol = 1e-6,
  double atol = 1e-9,
  String? reason,
}) {
  final prefix = reason == null ? '' : '$reason: ';
  expect(
    actual.length,
    equals(expected.length),
    reason: '${prefix}vector length mismatch',
  );

  var worstIndex = -1;
  var worstRatio = 0.0;
  var worstAbsErr = 0.0;
  var worstThreshold = 0.0;

  for (var i = 0; i < actual.length; i++) {
    final a = actual[i];
    final e = expected[i];
    if (!a.isFinite) {
      fail('${prefix}actual[$i] is not finite: $a (expected $e)');
    }
    if (!e.isFinite) {
      fail('${prefix}expected[$i] is not finite: $e (actual $a)');
    }
    final absErr = (a - e).abs();
    final threshold = atol + rtol * e.abs();
    if (absErr > threshold) {
      final ratio = threshold > 0.0 ? absErr / threshold : double.infinity;
      if (ratio > worstRatio) {
        worstRatio = ratio;
        worstIndex = i;
        worstAbsErr = absErr;
        worstThreshold = threshold;
      }
    }
  }

  if (worstIndex >= 0) {
    final a = actual[worstIndex];
    final e = expected[worstIndex];
    final relErr = e == 0.0 ? double.infinity : worstAbsErr / e.abs();
    fail(
      '${prefix}vector mismatch at index $worstIndex (len=${actual.length}):\n'
      '  actual[$worstIndex]:   $a\n'
      '  expected[$worstIndex]: $e\n'
      '  absErr:    $worstAbsErr '
      '(threshold: $worstThreshold, atol=$atol, rtol=$rtol)\n'
      '  relErr:    $relErr',
    );
  }
}

/// Asserts that two trajectories [actual] and [expected] match element-wise
/// across every time snapshot.
void expectCloseTrajectory(
  List<Float64List> actual,
  List<Float64List> expected, {
  List<double>? times,
  double rtol = 1e-5,
  double atol = 1e-8,
  String? reason,
}) {
  final prefix = reason == null ? '' : '$reason: ';
  expect(
    actual.length,
    equals(expected.length),
    reason: '${prefix}trajectory length mismatch',
  );
  for (var k = 0; k < actual.length; k++) {
    final tLabel = times != null && k < times.length ? ' (t=${times[k]})' : '';
    expectCloseVector(
      actual[k],
      expected[k],
      rtol: rtol,
      atol: atol,
      reason: '${prefix}step $k$tLabel',
    );
  }
}
