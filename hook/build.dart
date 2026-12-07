// Copyright (c) 2026, Moritz and sundials Dart package contributors.
// Licensed under the BSD 3-Clause License (see LICENSE).

import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:meta/meta.dart';
import 'package:sundials_solvers/src/hook_helpers/build_options.dart';
import 'package:sundials_solvers/src/hook_helpers/fetcher.dart';
import 'package:sundials_solvers/src/hook_helpers/hashes.dart'
    show fileHashes, version;
import 'package:sundials_solvers/src/hook_helpers/prebuilt.dart';
import 'package:sundials_solvers/src/hook_helpers/target.dart';

/// Entry point for the `sundials` native build hook.
Future<void> main(List<String> args) => runSundialsBuildHook(args);

/// Executes the `sundials` native build hook.
///
/// Optional overrides are strictly for in-process testing via
/// `testCodeBuildHook` and are never populated from user-defines.
@visibleForTesting
Future<void> runSundialsBuildHook(
  List<String> args, {
  @visibleForTesting Map<String, String>? fileHashesOverride,
  @visibleForTesting String? versionOverride,
  @visibleForTesting ArtifactFetcher? fetcherOverride,
}) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) {
      return;
    }

    final codeConfig = input.config.code;
    if (codeConfig.linkModePreference == LinkModePreference.static) {
      throw UnsupportedError(
        'package:sundials_solvers currently supports dynamic linking only '
        '(LinkModePreference.static is unsupported).',
      );
    }

    final options = SundialsBuildOptions.fromDefines(input.userDefines);
    final target = SundialsTarget.fromCodeConfig(codeConfig);

    switch (options.buildMode) {
      case SundialsBuildMode.system:
        _addSystemAsset(
          input: input,
          output: output,
          target: target,
          options: options,
        );
      case SundialsBuildMode.local:
        await _addLocalAsset(
          input: input,
          output: output,
          target: target,
          options: options,
        );
      case SundialsBuildMode.fetch:
        await _addFetchedAsset(
          input: input,
          output: output,
          target: target,
          options: options,
          hashes: fileHashesOverride ?? fileHashes,
          releaseVersion: versionOverride ?? version,
          fetcher: fetcherOverride ?? ArtifactFetcher(),
        );
    }

    output.dependencies.add(input.packageRoot.resolve('pubspec.yaml'));
  });
}

void _addSystemAsset({
  required BuildInput input,
  required BuildOutputBuilder output,
  required SundialsTarget target,
  required SundialsBuildOptions options,
}) {
  final lib = options.library ?? target.defaultSystemLibrary;
  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: sundialsAssetName,
      linkMode: DynamicLoadingSystem(Uri.file(lib)),
    ),
  );
}

Future<void> _addLocalAsset({
  required BuildInput input,
  required BuildOutputBuilder output,
  required SundialsTarget target,
  required SundialsBuildOptions options,
}) async {
  final sourceUri = _resolveLocalLibraryUri(
    explicitPath: options.localLibraryPath,
    directoryPath: options.localPath,
    canonicalName: target.canonicalName,
    artifactName: target.artifactName,
  );

  final outDir = Directory.fromUri(input.outputDirectory);
  await outDir.create(recursive: true);

  final dest = File.fromUri(outDir.uri.resolve(target.canonicalName));
  await _copyIfDifferent(File.fromUri(sourceUri), dest);

  output.dependencies.add(sourceUri);

  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: sundialsAssetName,
      linkMode: DynamicLoadingBundled(),
      file: dest.uri,
    ),
  );
}

Future<void> _copyIfDifferent(File source, File destination) async {
  final resolvedSource = await source.resolveSymbolicLinks();
  if (await destination.exists()) {
    final resolvedDest = await destination.resolveSymbolicLinks();
    if (resolvedSource == resolvedDest) {
      return;
    }
  }
  final tempDest = File(
    '${destination.path}.tmp.$pid.${DateTime.now().microsecondsSinceEpoch}',
  );
  var renamed = false;
  try {
    await File(resolvedSource).copy(tempDest.path);
    await tempDest.rename(destination.path);
    renamed = true;
  } finally {
    if (!renamed && await tempDest.exists()) {
      try {
        await tempDest.delete();
      } catch (_) {}
    }
  }
}

Uri _resolveLocalLibraryUri({
  required Uri? explicitPath,
  required Uri? directoryPath,
  required String canonicalName,
  required String artifactName,
}) {
  if (explicitPath != null) {
    final file = File.fromUri(explicitPath);
    if (!file.existsSync()) {
      throw FileSystemException(
        'Local SUNDIALS shared library not found.',
        file.path,
      );
    }
    return file.uri;
  }

  if (directoryPath == null) {
    throw ArgumentError(
      'Missing local path configuration for SUNDIALS shared library.',
    );
  }

  final normalizedDir = Directory.fromUri(directoryPath).uri;
  final canonicalFile = File.fromUri(normalizedDir.resolve(canonicalName));
  if (canonicalFile.existsSync()) {
    return canonicalFile.uri;
  }

  final artifactFile = File.fromUri(normalizedDir.resolve(artifactName));
  if (artifactFile.existsSync()) {
    return artifactFile.uri;
  }

  throw FileSystemException(
    'Local SUNDIALS shared library not found in '
    '${Directory.fromUri(normalizedDir).path} '
    '(checked $canonicalName and $artifactName).',
    canonicalFile.path,
  );
}

Future<void> _addFetchedAsset({
  required BuildInput input,
  required BuildOutputBuilder output,
  required SundialsTarget target,
  required SundialsBuildOptions options,
  required Map<String, String> hashes,
  required String releaseVersion,
  required ArtifactFetcher fetcher,
}) async {
  final prebuilt = SundialsPrebuiltLibraries(
    input: input,
    options: options,
    target: target,
    hashes: hashes,
    releaseVersion: releaseVersion,
    fetcher: fetcher,
  );
  // When linking is enabled (`dart build`, and Flutter's profile and release
  // builds), hook/link.dart links a dynamic library with only the functions
  // the application uses from the static library.
  final linking = input.config.linkingEnabled;
  if (linking && !prebuilt.hasStaticLibrary) {
    stdout.writeln(
      'sundials_solvers: release ${prebuilt.releaseVersion} has no static '
      'library for ${target.targetKey}, so the dynamic library is bundled '
      'without tree-shaking.',
    );
  }
  final static = linking && prebuilt.hasStaticLibrary;
  final library = await prebuilt.fetch(static: static);

  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: sundialsAssetName,
      linkMode: static ? StaticLinking() : DynamicLoadingBundled(),
      file: library,
    ),
    routing: static ? ToLinkHook(input.packageName) : const ToAppBundle(),
  );
}
