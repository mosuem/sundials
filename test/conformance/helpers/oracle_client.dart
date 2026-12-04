// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Exit code emitted by `tool/oracle/oracle.py` when `numpy` or `scipy` is
/// unavailable in the active Python environment.
const int oracleMissingDependencyExitCode = 3;

/// Exception thrown when the Python NumPy/SciPy differential oracle fails
/// to start, exits unexpectedly, or returns an error payload.
final class OracleException implements Exception {
  /// Creates an [OracleException].
  const OracleException(
    this.message, {
    required this.exitCode,
    this.code,
    this.stderr = '',
    this.stdout = '',
  });

  /// Human-readable error description.
  final String message;

  /// Process exit code (or `0` when the process remained alive and returned an
  /// error JSON payload).
  final int exitCode;

  /// Optional machine-readable error code returned by `oracle.py`.
  final String? code;

  /// Captured stderr output from the oracle process.
  final String stderr;

  /// Captured stdout output or offending JSON line.
  final String stdout;

  @override
  String toString() {
    final preview = stdout.length <= 500
        ? stdout
        : '${stdout.substring(0, 500)}... '
              '[truncated ${stdout.length - 500} chars]';
    final codePart = code == null ? '' : ', code=$code';
    return 'OracleException(exitCode=$exitCode$codePart): $message\n'
        'stderr: $stderr\n'
        'stdout: $preview';
  }
}

/// Typed result of a `solve_ivp` differential oracle request.
final class OracleIvpResult {
  /// Creates an [OracleIvpResult].
  const OracleIvpResult({
    required this.t,
    required this.y,
    required this.method,
    required this.nfev,
  });

  /// Output times returned by `scipy.integrate.solve_ivp`.
  final List<double> t;

  /// State vector snapshots corresponding to [t].
  final List<Float64List> y;

  /// SciPy integration method used (e.g. `'DOP853'`, `'Radau'`).
  final String method;

  /// Number of RHS evaluations reported by SciPy.
  final int nfev;
}

/// Typed result of a `solve_root` differential oracle request.
final class OracleRootResult {
  /// Creates an [OracleRootResult].
  const OracleRootResult({
    required this.u,
    required this.residualNorm,
    required this.method,
    required this.success,
  });

  /// Root vector returned by `scipy.optimize.root`.
  final Float64List u;

  /// Euclidean norm of the residual at [u].
  final double residualNorm;

  /// SciPy root-finding method used (e.g. `'hybr'`).
  final String method;

  /// Whether `scipy.optimize.root` reported `success == True`.
  final bool success;
}

/// Persistent line-delimited JSON IPC client for `tool/oracle/oracle.py`.
///
/// Spawns a single Python process running `oracle.py` and keeps stdin/stdout
/// open across requests to amortize NumPy/SciPy import cost across an entire
/// conformance test suite.
final class OracleClient {
  OracleClient._({
    required this.pythonExecutable,
    required this.oracleScriptPath,
    required this.scipyVersion,
    required this.numpyVersion,
    required Process process,
    required StreamIterator<String> stdoutLines,
    required StreamSubscription<String> stderrSub,
    required StringBuffer stderrBuffer,
  }) : _process = process,
       _stdoutLines = stdoutLines,
       _stderrSub = stderrSub,
       _stderrBuffer = stderrBuffer;

  /// Python executable used for this session.
  final String pythonExecutable;

  /// Resolved path to `tool/oracle/oracle.py`.
  final String oracleScriptPath;

  /// SciPy version reported by the oracle's `ping` handshake.
  final String scipyVersion;

  /// NumPy version reported by the oracle's `ping` handshake.
  final String numpyVersion;

  final Process _process;
  final StreamIterator<String> _stdoutLines;
  final StreamSubscription<String> _stderrSub;
  final StringBuffer _stderrBuffer;

  Future<void> _queue = Future<void>.value();
  bool _closed = false;

  /// Whether [close] has been called on this client.
  bool get isClosed => _closed;

  /// Resolves the Python interpreter: `ORACLE_PYTHON` if set and non-empty,
  /// otherwise `'python3'` from `PATH`.
  static String resolvePythonExecutable() {
    final envPython = Platform.environment['ORACLE_PYTHON'];
    if (envPython != null && envPython.trim().isNotEmpty) {
      return envPython.trim();
    }
    return 'python3';
  }

  /// Resolves the reference oracle script: `ORACLE_SCRIPT` if set and
  /// non-empty, otherwise `tool/oracle/oracle.py` under [Directory.current].
  static String resolveOracleScript() {
    final probed = <String>[];
    final envScript = Platform.environment['ORACLE_SCRIPT'];
    if (envScript != null && envScript.trim().isNotEmpty) {
      final path = envScript.trim();
      probed.add('ORACLE_SCRIPT=$path');
      if (File(path).existsSync()) {
        return path;
      }
    }
    final packageCandidate = p.join(
      Directory.current.path,
      'tool',
      'oracle',
      'oracle.py',
    );
    probed.add(packageCandidate);
    if (File(packageCandidate).existsSync()) {
      return packageCandidate;
    }
    throw StateError(
      'Unable to locate oracle.py (run `dart test` from the package root). '
      'Probed paths: ${probed.join(', ')}',
    );
  }

  /// Attempts to start a persistent `oracle.py` session and verify it with a
  /// `ping` handshake.
  ///
  /// - If `ORACLE_PYTHON` is set in the environment and starting or pinging
  ///   the oracle fails for any reason (including missing `scipy`), this throws
  ///   [OracleException] loudly so CI never silently skips conformance checks.
  /// - If `ORACLE_PYTHON` is unset and system `python3` lacks `numpy`/`scipy`
  ///   (exit code 3 / `MISSING_DEPENDENCY`) or is unavailable, this returns
  ///   `null` so local runs can gracefully skip only the oracle-backed tests.
  static Future<OracleClient?> tryStart({
    String? pythonExecutable,
    String? oracleScriptPath,
  }) async {
    final envPython = Platform.environment['ORACLE_PYTHON'];
    final explicitPython =
        pythonExecutable != null ||
        (envPython != null && envPython.trim().isNotEmpty);
    final py = pythonExecutable ?? resolvePythonExecutable();
    final script = oracleScriptPath ?? resolveOracleScript();

    final Process process;
    try {
      process = await Process.start(py, [script]);
    } on ProcessException catch (e) {
      if (!explicitPython) {
        return null;
      }
      throw OracleException(
        'Failed to start oracle interpreter "$py": ${e.message}',
        exitCode: e.errorCode,
      );
    }

    final stderrBuffer = StringBuffer();
    final stderrSub = process.stderr
        .transform(utf8.decoder)
        .listen(stderrBuffer.write);
    final stdoutLines = StreamIterator<String>(
      process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );

    Future<void> teardown() async {
      try {
        await process.stdin.close();
      } catch (_) {
        // Ignore broken pipe during failed startup teardown.
      }
      process.kill();
      await stdoutLines.cancel();
      await stderrSub.cancel();
    }

    try {
      process.stdin.writeln(jsonEncode({'op': 'ping'}));
      await process.stdin.flush();

      final hasLine = await stdoutLines.moveNext();
      if (!hasLine) {
        final code = await process.exitCode;
        await teardown();
        if (!explicitPython && code == oracleMissingDependencyExitCode) {
          return null;
        }
        throw OracleException(
          'Oracle exited before responding to ping',
          exitCode: code,
          stderr: stderrBuffer.toString(),
        );
      }

      final line = stdoutLines.current;
      final Object? decoded;
      try {
        decoded = jsonDecode(line);
      } on FormatException catch (e) {
        final code = await _tryExitCode(process);
        await teardown();
        throw OracleException(
          'Oracle returned invalid JSON during ping: ${e.message}',
          exitCode: code,
          stderr: stderrBuffer.toString(),
          stdout: line,
        );
      }

      if (decoded is! Map<Object?, Object?>) {
        await teardown();
        throw OracleException(
          'Expected JSON object from oracle ping, got ${decoded.runtimeType}',
          exitCode: 0,
          stderr: stderrBuffer.toString(),
          stdout: line,
        );
      }

      final map = decoded.cast<String, Object?>();
      final ok = map['ok'] == true;
      if (!ok) {
        final errCode = map['code'] as String?;
        final errMsg = (map['error'] as String?) ?? 'Unknown oracle ping error';
        if (errCode == 'MISSING_DEPENDENCY') {
          final exitCode = await process.exitCode;
          await teardown();
          if (!explicitPython && exitCode == oracleMissingDependencyExitCode) {
            return null;
          }
          throw OracleException(
            errMsg,
            exitCode: exitCode,
            code: errCode,
            stderr: stderrBuffer.toString(),
            stdout: line,
          );
        }
        await teardown();
        throw OracleException(
          errMsg,
          exitCode: 0,
          code: errCode,
          stderr: stderrBuffer.toString(),
          stdout: line,
        );
      }

      final scipyVersion = (map['scipy'] as String?) ?? 'unknown';
      final numpyVersion = (map['numpy'] as String?) ?? 'unknown';

      return OracleClient._(
        pythonExecutable: py,
        oracleScriptPath: script,
        scipyVersion: scipyVersion,
        numpyVersion: numpyVersion,
        process: process,
        stdoutLines: stdoutLines,
        stderrSub: stderrSub,
        stderrBuffer: stderrBuffer,
      );
    } catch (_) {
      await teardown();
      rethrow;
    }
  }

  static Future<int> _tryExitCode(Process process) async {
    try {
      return await process.exitCode.timeout(const Duration(seconds: 1));
    } on TimeoutException {
      return -1;
    }
  }

  /// Sends a single JSON [request] over the persistent connection and returns
  /// the decoded JSON response object.
  Future<Map<String, Object?>> call(Map<String, Object?> request) =>
      _enqueue(() => _sendAndReceive(request));

  /// Sends a batch of [requests] as a single `{'batch': requests}` message.
  Future<List<Map<String, Object?>>> callBatch(
    List<Map<String, Object?>> requests,
  ) async {
    if (requests.isEmpty) {
      return const [];
    }
    final resp = await call({'batch': requests});
    final rawResults = resp['results'];
    if (rawResults is! List<Object?>) {
      throw OracleException(
        'Oracle batch response missing "results" list',
        exitCode: 0,
        stdout: jsonEncode(resp),
      );
    }
    if (rawResults.length != requests.length) {
      throw OracleException(
        'Oracle batch length mismatch: expected ${requests.length}, '
        'got ${rawResults.length}',
        exitCode: 0,
        stdout: jsonEncode(resp),
      );
    }
    final out = <Map<String, Object?>>[];
    for (var i = 0; i < rawResults.length; i++) {
      final item = rawResults[i];
      if (item is! Map<Object?, Object?>) {
        throw OracleException(
          'Oracle batch item $i is not a JSON object: ${item.runtimeType}',
          exitCode: 0,
          stdout: item.toString(),
        );
      }
      final typed = item.cast<String, Object?>();
      if (typed['ok'] != true) {
        throw OracleException(
          'Oracle batch item $i failed: ${typed['error']}',
          exitCode: 0,
          code: typed['code'] as String?,
          stdout: jsonEncode(typed),
        );
      }
      out.add(typed);
    }
    return out;
  }

  /// Solves a named canonical ODE system via SciPy's `solve_ivp`.
  Future<OracleIvpResult> solveIvp({
    required String system,
    required List<double> tEval,
    double t0 = 0.0,
    List<double>? y0,
    Map<String, Object?>? params,
    String? method,
    double rtol = 1e-11,
    Object? atol = 1e-13,
    double? maxStep,
  }) async {
    final req = <String, Object?>{
      'op': 'solve_ivp',
      'system': system,
      't0': t0,
      't_eval': toJsonDoubles(tEval),
      'rtol': rtol,
      'atol': atol is List<double> ? toJsonDoubles(atol) : atol,
      if (y0 != null) 'y0': toJsonDoubles(y0),
      'params': ?params,
      'method': ?method,
      'max_step': ?maxStep,
    };
    final resp = await call(req);
    return OracleIvpResult(
      t: oracleDoubleList(resp, 't'),
      y: oracleFloat64Rows(resp, 'y'),
      method: resp['method'] as String,
      nfev: oracleInt(resp, 'nfev'),
    );
  }

  /// Solves a named canonical nonlinear algebraic system via SciPy's
  /// `scipy.optimize.root`.
  Future<OracleRootResult> solveRoot({
    required String system,
    List<double>? u0,
    Map<String, Object?>? params,
    String? method,
    double tol = 1e-12,
  }) async {
    final req = <String, Object?>{
      'op': 'solve_root',
      'system': system,
      'tol': tol,
      if (u0 != null) 'u0': toJsonDoubles(u0),
      'params': ?params,
      'method': ?method,
    };
    final resp = await call(req);
    return OracleRootResult(
      u: oracleFloat64List(resp, 'u'),
      residualNorm: oracleDouble(resp, 'residual_norm'),
      method: resp['method'] as String,
      success: resp['success'] as bool,
    );
  }

  /// Closes stdin and shuts down the persistent Python oracle process.
  ///
  /// Safe to call multiple times (idempotent).
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    try {
      await _process.stdin.close();
    } catch (_) {
      // Ignore if already closed.
    }
    try {
      await _process.exitCode.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      _process.kill();
      await _process.exitCode;
    }
    await _stdoutLines.cancel();
    await _stderrSub.cancel();
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<Map<String, Object?>> _sendAndReceive(
    Map<String, Object?> payload,
  ) async {
    if (_closed) {
      throw StateError('OracleClient has already been closed.');
    }
    _process.stdin.writeln(jsonEncode(payload));
    await _process.stdin.flush();

    final hasLine = await _stdoutLines.moveNext();
    if (!hasLine) {
      final exitCode = await _process.exitCode;
      throw OracleException(
        'Oracle process terminated unexpectedly while awaiting response',
        exitCode: exitCode,
        stderr: _stderrBuffer.toString(),
      );
    }

    final line = _stdoutLines.current;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException catch (e) {
      throw OracleException(
        'Oracle returned invalid JSON: ${e.message}',
        exitCode: 0,
        stderr: _stderrBuffer.toString(),
        stdout: line,
      );
    }

    if (decoded is! Map<Object?, Object?>) {
      throw OracleException(
        'Expected JSON object response from oracle, got ${decoded.runtimeType}',
        exitCode: 0,
        stderr: _stderrBuffer.toString(),
        stdout: line,
      );
    }

    final map = decoded.cast<String, Object?>();
    if (map['ok'] != true) {
      throw OracleException(
        'Oracle returned error: ${map['error']}',
        exitCode: 0,
        code: map['code'] as String?,
        stderr: _stderrBuffer.toString(),
        stdout: line,
      );
    }
    return map;
  }
}

/// Extracts a finite `double` field from an oracle response.
double oracleDouble(Map<String, Object?> resp, String key) {
  final value = resp[key];
  if (value is! num) {
    throw StateError(
      'Expected numeric oracle field "$key", got ${value.runtimeType}: $value',
    );
  }
  return value.toDouble();
}

/// Extracts an `int` field from an oracle response.
int oracleInt(Map<String, Object?> resp, String key) {
  final value = resp[key];
  if (value is! num) {
    throw StateError(
      'Expected integer oracle field "$key", got ${value.runtimeType}: $value',
    );
  }
  return value.toInt();
}

/// Extracts a flat numeric list from an oracle response as `List<double>`.
List<double> oracleDoubleList(Map<String, Object?> resp, String key) {
  final value = resp[key];
  if (value is! List<Object?>) {
    throw StateError(
      'Expected list oracle field "$key", got ${value.runtimeType}: $value',
    );
  }
  return List<double>.generate(
    value.length,
    (i) => (value[i]! as num).toDouble(),
  );
}

/// Extracts a flat numeric list from an oracle response as [Float64List].
Float64List oracleFloat64List(Map<String, Object?> resp, String key) {
  final value = resp[key];
  if (value is! List<Object?>) {
    throw StateError(
      'Expected list oracle field "$key", got ${value.runtimeType}: $value',
    );
  }
  final out = Float64List(value.length);
  for (var i = 0; i < value.length; i++) {
    out[i] = (value[i]! as num).toDouble();
  }
  return out;
}

/// Extracts a 2D list of numeric rows from an oracle response as
/// `List<Float64List>`.
List<Float64List> oracleFloat64Rows(Map<String, Object?> resp, String key) {
  final value = resp[key];
  if (value is! List<Object?>) {
    throw StateError(
      'Expected 2D list oracle field "$key", got ${value.runtimeType}: $value',
    );
  }
  final rows = <Float64List>[];
  for (var r = 0; r < value.length; r++) {
    final rawRow = value[r];
    if (rawRow is! List<Object?>) {
      throw StateError(
        'Expected list at "$key[$r]", got ${rawRow.runtimeType}',
      );
    }
    final row = Float64List(rawRow.length);
    for (var c = 0; c < rawRow.length; c++) {
      row[c] = (rawRow[c]! as num).toDouble();
    }
    rows.add(row);
  }
  return rows;
}

/// Converts [data] into a JSON-encodable `List<double>`, asserting every
/// element is finite.
List<double> toJsonDoubles(List<double> data) {
  final out = List<double>.filled(data.length, 0.0);
  for (var i = 0; i < data.length; i++) {
    final v = data[i];
    if (!v.isFinite) {
      throw ArgumentError(
        'Non-finite value $v at index $i cannot be sent to oracle',
      );
    }
    out[i] = v;
  }
  return out;
}
