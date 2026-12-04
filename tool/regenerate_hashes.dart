// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:sundials_solvers/src/hook_helpers/build_options.dart';
import 'package:sundials_solvers/src/hook_helpers/fetcher.dart';
import 'package:sundials_solvers/src/hook_helpers/target.dart';

const String _defaultRepo = 'mosuem/sundials';
const String _defaultOutputPath = 'lib/src/hook_helpers/hashes.dart';

Future<void> main(List<String> args) async {
  final _CliArgs parsed;
  try {
    parsed = _parseArgs(args);
  } on FormatException catch (e) {
    stderr.writeln('Error: ${e.message}');
    _printUsage(stderr);
    exitCode = 2;
    return;
  }
  if (parsed.showHelp) {
    _printUsage();
    return;
  }

  if (parsed.localDir != null &&
      (parsed.baseUrl != null || parsed.explicitRepo)) {
    stderr.writeln(
      'Error: --dir is mutually exclusive with --base-url and --repo.',
    );
    _printUsage(stderr);
    exitCode = 2;
    return;
  }

  final String version;
  try {
    version = SundialsBuildOptions.validateReleaseVersion(parsed.version ?? '');
  } on FormatException catch (e) {
    stderr.writeln('Error: ${e.message}');
    _printUsage(stderr);
    exitCode = 2;
    return;
  }

  final outputFile = File(parsed.outputPath);
  if (parsed.outputPath.trim().isEmpty ||
      await Directory(parsed.outputPath).exists()) {
    stderr.writeln(
      'Error: invalid --output path "${parsed.outputPath}" '
      '(must be a non-empty file path, not an existing directory).',
    );
    exitCode = 2;
    return;
  }

  final artifacts = allArtifactNames;
  final hashes = <String, String>{};
  final missing = <String>[];

  if (parsed.localDir != null) {
    final dir = Directory(parsed.localDir!);
    if (!await dir.exists()) {
      stderr.writeln('Error: directory does not exist: ${dir.path}');
      exitCode = 1;
      return;
    }

    for (final artifact in artifacts) {
      final file = File(p.join(dir.path, artifact));
      if (!await file.exists()) {
        stderr.writeln('Missing local artifact: ${file.path}');
        missing.add(artifact);
        continue;
      }
      final digest = await computeFileSha256(file);
      hashes[artifact] = digest;
      stdout.writeln('$digest  $artifact');
    }
  } else {
    final Uri baseUri;
    try {
      final baseUrlRaw =
          parsed.baseUrl ??
          'https://github.com/${parsed.repo}/releases/download';
      baseUri = SundialsBuildOptions.parseReleaseBaseUrl(baseUrlRaw);
    } on FormatException catch (e) {
      stderr.writeln('Error: ${e.message}');
      exitCode = 2;
      return;
    }
    final options = SundialsBuildOptions(
      buildMode: SundialsBuildMode.fetch,
      releaseBaseUrl: baseUri,
    );

    final httpClient = HttpClient();
    httpClient.connectionTimeout = const Duration(seconds: 15);
    try {
      for (final artifact in artifacts) {
        final uri = options.artifactUri(version, artifact);
        try {
          final request = await httpClient
              .getUrl(uri)
              .timeout(const Duration(seconds: 60));
          request.followRedirects = true;
          request.maxRedirects = 5;
          final response = await request.close().timeout(
            const Duration(seconds: 60),
          );
          if (response.statusCode != HttpStatus.ok) {
            try {
              await response.drain<void>().timeout(const Duration(seconds: 60));
            } catch (_) {}
            stderr.writeln(
              'Missing remote artifact (HTTP ${response.statusCode}): $uri',
            );
            missing.add(artifact);
            continue;
          }
          final digest =
              (await sha256
                      .bind(response)
                      .first
                      .timeout(const Duration(seconds: 60)))
                  .toString();
          hashes[artifact] = digest;
          stdout.writeln('$digest  $artifact');
        } on Exception catch (e) {
          stderr.writeln('Failed fetching artifact $uri: $e');
          missing.add(artifact);
        }
      }
    } finally {
      httpClient.close(force: true);
    }
  }

  if (missing.isNotEmpty && !parsed.allowPartial) {
    stderr.writeln(
      'Error: ${missing.length}/${artifacts.length} artifacts missing; '
      'refusing to overwrite ${parsed.outputPath}. '
      'Pass --allow-partial to write a partial manifest.',
    );
    exitCode = 1;
    return;
  }

  final content = _renderHashesFile(version: version, hashes: hashes);
  await _writeFileAtomically(outputFile, content);
  stdout.writeln(
    'Wrote ${hashes.length}/${artifacts.length} hashes for $version to '
    '${parsed.outputPath}.',
  );
}

String _renderHashesFile({
  required String version,
  required Map<String, String> hashes,
}) {
  final escapedVersion = version
      .replaceAll(r'\', r'\\')
      .replaceAll("'", r"\'")
      .replaceAll(r'$', r'\$');
  final buffer = StringBuffer()
    ..writeln(
      '// Copyright (c) 2026, Moritz and sundials Dart package contributors.',
    )
    ..writeln('// Licensed under the BSD 3-Clause License (see LICENSE).')
    ..writeln()
    ..writeln('// ignore_for_file: public_member_api_docs')
    ..writeln()
    ..writeln(
      '// THIS FILE IS AUTOGENERATED BY `tool/regenerate_hashes.dart`. '
      'TO UPDATE, RUN',
    )
    ..writeln('//')
    ..writeln('//    dart run tool/regenerate_hashes.dart --version <tag>')
    ..writeln('//')
    ..writeln()
    ..writeln("const String version = '$escapedVersion';")
    ..writeln();

  if (hashes.isEmpty) {
    buffer.writeln(
      'const Map<String, String> fileHashes = <String, String>{};',
    );
    return buffer.toString();
  }

  buffer.writeln('const Map<String, String> fileHashes = <String, String>{');
  for (final entry in hashes.entries) {
    buffer
      ..writeln("  '${entry.key}':")
      ..writeln("      '${entry.value}',");
  }
  buffer.writeln('};');
  return buffer.toString();
}

Future<void> _writeFileAtomically(File destination, String content) async {
  await destination.parent.create(recursive: true);
  final random = Random();
  final tempFile = File(
    p.join(
      destination.parent.path,
      '.${p.basename(destination.path)}.tmp.$pid.'
      '${DateTime.now().microsecondsSinceEpoch}.'
      '${random.nextInt(1 << 32)}',
    ),
  );

  var renamed = false;
  try {
    await tempFile.writeAsString(content);
    await tempFile.rename(destination.path);
    renamed = true;
  } finally {
    if (!renamed && await tempFile.exists()) {
      try {
        await tempFile.delete();
      } catch (_) {
        // Best-effort cleanup.
      }
    }
  }
}

final class _CliArgs {
  final String? version;
  final String? localDir;
  final String repo;
  final bool explicitRepo;
  final String? baseUrl;
  final String outputPath;
  final bool allowPartial;
  final bool showHelp;

  const _CliArgs({
    required this.version,
    required this.localDir,
    required this.repo,
    required this.explicitRepo,
    required this.baseUrl,
    required this.outputPath,
    required this.allowPartial,
    required this.showHelp,
  });
}

_CliArgs _parseArgs(List<String> args) {
  String? version;
  String? localDir;
  var repo = _defaultRepo;
  var explicitRepo = false;
  String? baseUrl;
  var outputPath = _defaultOutputPath;
  var allowPartial = false;
  var showHelp = false;

  String requireValue(int index, String flag) {
    if (index + 1 >= args.length) {
      throw FormatException('Missing value for $flag.');
    }
    return args[index + 1];
  }

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-h' || arg == '--help') {
      showHelp = true;
    } else if (arg == '--version') {
      version = requireValue(i, arg);
      i++;
    } else if (arg.startsWith('--version=')) {
      version = arg.substring('--version='.length);
    } else if (arg == '--dir') {
      localDir = requireValue(i, arg);
      i++;
    } else if (arg.startsWith('--dir=')) {
      localDir = arg.substring('--dir='.length);
    } else if (arg == '--repo') {
      repo = requireValue(i, arg);
      explicitRepo = true;
      i++;
    } else if (arg.startsWith('--repo=')) {
      repo = arg.substring('--repo='.length);
      explicitRepo = true;
    } else if (arg == '--base-url') {
      baseUrl = requireValue(i, arg);
      i++;
    } else if (arg.startsWith('--base-url=')) {
      baseUrl = arg.substring('--base-url='.length);
    } else if (arg == '--output') {
      outputPath = requireValue(i, arg);
      i++;
    } else if (arg.startsWith('--output=')) {
      outputPath = arg.substring('--output='.length);
    } else if (arg == '--allow-partial') {
      allowPartial = true;
    } else if (arg.startsWith('-')) {
      throw FormatException('Unknown flag: $arg');
    } else if (version == null) {
      version = arg;
    } else {
      throw FormatException('Unexpected positional argument: $arg');
    }
  }

  return _CliArgs(
    version: version,
    localDir: localDir,
    repo: repo,
    explicitRepo: explicitRepo,
    baseUrl: baseUrl,
    outputPath: outputPath,
    allowPartial: allowPartial,
    showHelp: showHelp,
  );
}

void _printUsage([IOSink? sink]) {
  (sink ?? stdout).writeln('''
Usage: dart run tool/regenerate_hashes.dart --version <tag> [options]

Options:
  --version <tag>      Release version tag (also accepted as positional arg).
  --dir <local_dir>    Compute hashes from local artifact files instead of HTTP.
  --repo <owner/name>  GitHub repository (default: $_defaultRepo).
  --base-url <url>     Custom download base URL (overrides --repo).
  --output <path>      Output Dart file (default: $_defaultOutputPath).
  --allow-partial      Allow writing manifest even if some artifacts are missing.
  -h, --help           Show this usage text.
''');
}
