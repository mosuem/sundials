// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:io';

import 'package:hooks/hooks.dart';
import 'package:meta/meta.dart';

/// Default GitHub Releases base URL for prebuilt `sundials` binaries.
const String defaultReleaseBaseUrl =
    'https://github.com/mosuem/sundials/releases/download';

/// Native library resolution mode for `package:sundials_solvers`.
enum SundialsBuildMode {
  /// Download prebuilt binaries from pinned GitHub Releases with SHA-256
  /// verification.
  fetch,

  /// Resolve a system-installed shared library dynamically at runtime.
  system,

  /// Bundle a locally provided shared library.
  local,
}

/// Parsed user-defines controlling `package:sundials_solvers` `hook/build.dart`.
@immutable
final class SundialsBuildOptions {
  /// Selected native library resolution mode.
  final SundialsBuildMode buildMode;

  /// Optional override for the system library name or absolute path.
  final String? library;

  /// Optional normalized directory URI containing local shared libraries.
  final Uri? localPath;

  /// Optional explicit file URI for the local SUNDIALS shared library.
  final Uri? localLibraryPath;

  /// Base URL from which prebuilt release artifacts are fetched.
  final Uri releaseBaseUrl;

  /// Creates validated build options.
  const SundialsBuildOptions({
    required this.buildMode,
    required this.releaseBaseUrl,
    this.library,
    this.localPath,
    this.localLibraryPath,
  });

  /// Parses `hooks.user_defines.sundials_solvers` with strict validation.
  ///
  /// Defaults to [SundialsBuildMode.fetch] only when `buildMode` is omitted
  /// (`null`). Throws [FormatException] with actionable configuration
  /// instructions on invalid types, empty values, or unrecognized modes.
  ///
  /// Never reads expected SHA-256 hash overrides from user-defines.
  factory SundialsBuildOptions.fromDefines(HookInputUserDefines defines) {
    final buildMode = _parseBuildMode(defines['buildMode']);
    final library = _readOptionalString(defines, 'library');
    final rawBaseUrl = _readOptionalString(defines, 'releaseBaseUrl');
    final releaseBaseUrl = parseReleaseBaseUrl(
      rawBaseUrl ?? defaultReleaseBaseUrl,
    );
    final localPath = _readOptionalPath(
      defines,
      'localPath',
      isDirectory: true,
    );
    final localLibraryPath = _readOptionalPath(defines, 'localLibraryPath');

    if (buildMode == SundialsBuildMode.local &&
        localPath == null &&
        localLibraryPath == null) {
      throw FormatException(
        _formatUsageError(
          'buildMode "local" requires either "localPath" (directory) or '
          '"localLibraryPath" (file).',
        ),
      );
    }

    return SundialsBuildOptions(
      buildMode: buildMode,
      library: library,
      localPath: localPath,
      localLibraryPath: localLibraryPath,
      releaseBaseUrl: releaseBaseUrl,
    );
  }

  /// Resolves the download [Uri] for [artifactName] under [version].
  Uri artifactUri(String version, String artifactName) {
    final normalizedVersion = version.replaceAll(RegExp(r'^/+|/+$'), '');
    final normalizedArtifact = artifactName.replaceAll(RegExp(r'^/+'), '');
    final baseWithSlash = releaseBaseUrl.path.endsWith('/')
        ? releaseBaseUrl
        : releaseBaseUrl.replace(path: '${releaseBaseUrl.path}/');
    return baseWithSlash.resolve('$normalizedVersion/$normalizedArtifact');
  }

  /// Parses and validates an HTTP(S) release base URL.
  static Uri parseReleaseBaseUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
      throw FormatException(
        _formatUsageError(
          'Invalid user-define "releaseBaseUrl": "$rawUrl". '
          'Expected an http:// or https:// URL with a non-empty host and no '
          'query or fragment.',
        ),
      );
    }
    final normalizedPath = uri.path.replaceFirst(RegExp(r'/+$'), '');
    return uri.replace(path: normalizedPath);
  }

  static final RegExp _releaseTagPattern = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9._+-]*$',
  );

  /// Validates and trims a release version tag.
  static String validateReleaseVersion(String rawVersion) {
    final trimmed = rawVersion.trim();
    if (trimmed.isEmpty ||
        trimmed.contains('..') ||
        !_releaseTagPattern.hasMatch(trimmed)) {
      throw FormatException(
        'Invalid release version tag "$rawVersion". Expected characters '
        '[A-Za-z0-9._+-] without "..", slashes, whitespace, or control chars.',
      );
    }
    return trimmed;
  }

  static SundialsBuildMode _parseBuildMode(Object? raw) {
    if (raw == null) {
      return SundialsBuildMode.fetch;
    }
    if (raw is! String) {
      throw FormatException(
        _formatUsageError(
          'Invalid user-define "buildMode": expected String, '
          'got ${raw.runtimeType}.',
        ),
      );
    }
    return switch (raw.trim()) {
      'fetch' => SundialsBuildMode.fetch,
      'system' => SundialsBuildMode.system,
      'local' => SundialsBuildMode.local,
      _ => throw FormatException(
        _formatUsageError(
          'Unsupported buildMode "$raw". Expected one of: '
          '${SundialsBuildMode.values.map((m) => m.name).join(', ')}.',
        ),
      ),
    };
  }

  static String? _readOptionalString(HookInputUserDefines defines, String key) {
    final raw = defines[key];
    if (raw == null) {
      return null;
    }
    if (raw is! String) {
      throw FormatException(
        _formatUsageError(
          'Invalid user-define "$key": expected String, '
          'got ${raw.runtimeType}.',
        ),
      );
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw FormatException(
        _formatUsageError('Invalid user-define "$key": must not be empty.'),
      );
    }
    return trimmed;
  }

  static Uri? _readOptionalPath(
    HookInputUserDefines defines,
    String key, {
    bool isDirectory = false,
  }) {
    // Inspect the raw value first so non-Strings and empty Strings fail
    // explicitly instead of silently resolving to null or basePath.
    final raw = defines[key];
    if (raw == null) {
      return null;
    }
    if (raw is! String) {
      throw FormatException(
        _formatUsageError(
          'Invalid user-define "$key": expected path String, '
          'got ${raw.runtimeType}.',
        ),
      );
    }
    if (raw.trim().isEmpty) {
      throw FormatException(
        _formatUsageError('Invalid user-define "$key": must not be empty.'),
      );
    }
    final resolved = defines.path(key);
    if (resolved == null) {
      throw FormatException(
        _formatUsageError('Failed to resolve path user-define "$key".'),
      );
    }
    return isDirectory ? Directory.fromUri(resolved).uri : resolved;
  }

  static String _formatUsageError(String detail) =>
      '''
$detail

Configure `sundials_solvers` build mode in your root pubspec.yaml:

* fetch (default): Download prebuilt binaries from GitHub Releases with SHA-256 verification.
```yaml
hooks:
  user_defines:
    sundials_solvers:
      buildMode: fetch
```

* system: Use a system-installed SUNDIALS dynamic library.
```yaml
hooks:
  user_defines:
    sundials_solvers:
      buildMode: system
      # Optional library name or absolute path override:
      # library: libsundials.so
```

* local: Bundle a locally built SUNDIALS shared library.
```yaml
hooks:
  user_defines:
    sundials_solvers:
      buildMode: local
      localPath: path/to/libs/
      # Or specify the file explicitly:
      # localLibraryPath: path/to/libsundials.so
```
''';

  @override
  String toString() =>
      'SundialsBuildOptions('
      'buildMode: ${buildMode.name}, '
      'library: $library, '
      'localPath: $localPath, '
      'localLibraryPath: $localLibraryPath, '
      'releaseBaseUrl: $releaseBaseUrl)';
}
